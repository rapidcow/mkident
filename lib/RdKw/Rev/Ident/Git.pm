package RdKw::Rev::Ident::Git;
# $Id: Rev/Ident/Git.pm v0.00_00 2026-12-30 00:22:04 -0000 claude $

use 5.008;
use strict;
use warnings;

use version 0.9913;
our $VERSION = '0.00_00';
$VERSION = version->parse($VERSION);

use RdKw::Rev::Ident::App;
our @ISA = qw( RdKw::Rev::Ident::App );

=head1 NAME

Rev::Ident::Git - the git-mkident command

=head1 SYNOPSIS

    use RdKw::Rev::Ident::Git;
    exit RdKw::Rev::Ident::Git->main;

=head1 DESCRIPTION

This is the implementation of L<git-mkident(1)>.  It adds the C<git_*>
variables to L<RdKw::Rev::Ident::App>, and writes to the index and to HEAD.

=cut

use Encode ();
use Fcntl qw( O_CREAT O_EXCL O_WRONLY );
use File::Spec;
use IPC::Open2 qw( open2 );

use RdKw::I18N::CodeSets::Functions qw( diag qq_ascii to_fs );
use RdKw::Rev::Ident qw( from_bytes from_epoch local_zone );
use RdKw::Rev::Ident::Output;

sub usage
{
	my ($class, $prog) = @_;
	my $common = '[-C codeset]... [-0[octal]] [-e]';
	<<EOF;
usage: $prog $common [-o -|-o file] [-x|-X keyword]... [--] [file]...
       $prog $common [-o -|-o file] [-nt] [-i|-I keyword[:value]]... [--] [file]...
       $prog $common [-aw] [-npt] [-Z[ac]] [-i|-I keyword[:value]]... [--] [file]...
       $prog -h | -V
EOF
}

sub flags { 'ehntVawp'; }

# -Z takes nothing but the letters glued to it.
sub parse_flag
{
	my ($self, $c, $rest) = @_;
	return 0 unless $c eq 'Z';
	my $who = length $$rest ? $$rest : 'ac';
	$$rest = '';
	$who =~ /\A[ac]+\z/
		or RdKw::Rev::Ident::App::_usage(diag("-Z %q should be `a', `c', or both", $who));
	$self->{zulu}->{$_} = 1 foreach split //, $who;
	1;
}

# -w alone can still rewrite the time zones of HEAD.
sub is_write
{
	my ($self) = @_;
	$self->SUPER::is_write || (!@{ $self->{refs} } && $self->{opt}->{w});
}

sub default_files
{
	my ($self) = @_;
	@{ $self->{refs} } || !$self->{write} ? '-' : ();
}

sub check_opts
{
	my ($self, @files) = @_;
	my $opt = $self->{opt};
	my $usage = \&RdKw::Rev::Ident::App::_usage;
	foreach (qw( a w )) {
		$opt->{$_} && !$self->{write} and $usage->("-$_ should have -i or -I");
	}
	$opt->{p} && !$opt->{w} and $usage->('-p should have -w');
	$self->{zulu} && !$opt->{w} and $usage->('-Z should have -w');
	if ($opt->{a} || $opt->{w}) {
		defined $opt->{o} and $usage->('-o should be used without -a and -w');
		grep { $_ eq '-' } @files
			and $usage->('-a and -w should have named files');
		@files && !@{ $self->{refs} } and $usage->('-w should have -i or -I to modify a file');
	}
	$self->SUPER::check_opts(@files) if @files;

	$self->_find_repository;
	$self->_plan_head if $opt->{w};
}

# --- running git

# Run git with bytes as its input, and return its output and its status.
sub _try_git
{
	my ($in, @args) = @_;
	# A git that fails early closes the pipe, and its status tells us.
	local $SIG{PIPE} = sub { };
	local $?;
	my $pid = open2(my $out, my $to, 'git', @args);
	binmode $to;
	binmode $out;
	print $to $in if length $in;
	close $to;
	my $bytes = do { local $/; <$out>; };
	close $out;
	waitpid $pid, 0;
	(defined $bytes ? $bytes : '', $?);
}

sub _git
{
	my ($in, @args) = @_;
	my ($out, $status) = _try_git($in, @args);
	$status == 0 or die diag("git %s failed", $args[0]) . "\n";
	$out;
}

sub _git_line { chomp(my $s = _git('', @_)); $s; }

sub _find_repository
{
	my ($self) = @_;
	my $dir = _git_line(qw( rev-parse --absolute-git-dir ));
	my $top = _git_line(qw( rev-parse --show-toplevel ));
	# git reads a relative GIT_INDEX_FILE from the top level.
	my $index = defined $ENV{GIT_INDEX_FILE} && length $ENV{GIT_INDEX_FILE}
		? File::Spec->rel2abs($ENV{GIT_INDEX_FILE}, $top)
		: File::Spec->catfile($dir, 'index');
	$ENV{GIT_DIR} = $dir;
	$ENV{GIT_WORK_TREE} = $top;
	$ENV{GIT_INDEX_FILE} = $index;
	# A `*' in a file name is no pattern.
	$ENV{GIT_LITERAL_PATHSPECS} = 1;
	@{$self}{qw( git_dir index )} = ($dir, $index);
}

# --- variables

sub _fs { to_fs($_[0], { prog => undef }); }

# The path from the top level, in bytes
sub _full_name
{
	my ($self, $file) = @_;
	$file eq '-' and die diag("the standard input should have a name for git") . "\n";
	return $self->{name}->{$file} if defined $self->{name}->{$file};
	my ($name) = split /\0/, _git('', qw( ls-files -z -c -o --full-name -- ), _fs($file));
	defined $name or die diag("%q should be a file in the work tree of git", $file) . "\n";
	$self->{name}->{$file} = $name;
}

# The last commit that modified the file, and was not just a rename
sub _last_commit
{
	my ($self, $file) = @_;
	$self->_full_name($file);
	return $self->{commit}->{$file} if defined $self->{commit}->{$file};
	open my $log, '-|', qw( git -c log.showRoot=true log --follow -M100%
		--no-color --no-show-signature --format=%H --name-status -- ), _fs($file)
		or die diag("cannot run git log: %m") . "\n";
	my ($oid, $found);
	while (<$log>) {
		if (/\A([0-9a-f]{40,})\n/) {
			$oid = $1;
		} elsif (/\A[A-Z]/ && !/\AR100\t/) {
			$found = $oid;
			last;
		}
	}
	{
		# We might not have read everything.
		local $?;
		close $log;
	}
	defined $found or die diag("%q should be in a commit", $file) . "\n";
	$self->{commit}->{$file} = $found;
}

# The header of a commit object.  Unlike git log, it tells -0000 from +0000.
sub _header
{
	my ($raw) = @_;
	my ($head) = split /\n\n/, $raw, 2;
	my %header;
	foreach (split /\n/, $head) {
		/\A(tree|author|committer|encoding) (.*)\z/s or next;
		$header{$1} = $2 unless exists $header{$1};
	}
	\%header;
}

sub _person
{
	my ($self, $file, $who) = @_;
	my $oid = $self->_last_commit($file);
	my $h = $self->{header}->{$oid} ||= _header(_git('', qw( cat-file commit ), $oid));
	my $line = $h->{$who};
	if (defined $h->{encoding} && (my $enc = Encode::find_encoding($h->{encoding}))) {
		$line = Encode::encode('UTF-8', $enc->decode($line));
	}
	_parse_person($line);
}

sub _parse_person
{
	my ($line) = @_;
	$line =~ /\A(.*?) ?<([^>]*)> (-?[0-9]+) ([-+][0-9]{4})\z/s
		or die diag("%q should be a name, an address, and a time", from_bytes($line)) . "\n";
	+{ line => $line, name => $1, mail => $2, epoch => $3, zone => $4 };
}

# The name and address according to .mailmap
sub _map_person
{
	my ($p) = @_;
	my $s = _git_line('check-mailmap', length $p->{name}
		? "$p->{name} <$p->{mail}>" : "<$p->{mail}>");
	($s =~ /\A(.*?) ?<([^>]*)>\z/s) ? { %$p, name => $1, mail => $2 } : $p;
}

my %LONG = (
	date => 'date', time => 'time', datetime => 'i', unixtime => 't',
	name => 'n', Name => 'N', mail => 'e', Mail => 'E', user => 'l', User => 'L',
);

sub variable
{
	my ($self, $ctx, $name, $field) = @_;
	my $file = $ctx->{file};
	if ($name eq 'git_name') {
		return if defined $field;
		return $self->literal($self->_full_name($file), 'path');
	}
	$name eq 'git_HEAD' or return $self->SUPER::variable($ctx, $name, $field);
	return ($self->_last_commit($file), 'chars') unless defined $field;

	my ($who, $f) = ($field =~ /\A([ac])(?:\.([A-Za-z]+))?\z/) or return;
	$f = $LONG{$f} if defined $f && exists $LONG{$f};
	!defined $f || $f =~ /\A(?:[tinelNEL]|date|time|zone)\z/ or return;
	my $p = $self->_person($file, $who eq 'a' ? 'author' : 'committer');
	defined $f or return $self->literal($p->{line}, 'words');
	return ("$p->{epoch} $p->{zone}", 'words') if $f eq 't';
	return ($p->{zone}, 'atom') if $f eq 'zone';
	if ($f =~ /\A(?:i|date|time)\z/) {
		my ($date, $time) = from_epoch($p->{epoch}, $p->{zone});
		return $f eq 'date' ? ($date, 'atom') : $f eq 'time' ? ($time, 'atom')
			: ("$date $time $p->{zone}", 'words');
	}
	$p = _map_person($p) if $f =~ /[NEL]/;
	return $self->literal($p->{name}, 'words') if lc $f eq 'n';
	my $mail = $p->{mail};
	$mail =~ s/\@.*//s if lc $f eq 'l';
	$self->literal($mail, 'words');
}

# --- writing

# Decide on the new author and committer of HEAD.  Variables still read the old
# ones.
sub _plan_head
{
	my ($self) = @_;
	my ($zulu, $keep) = ($self->{zulu} || {}, $self->{opt}->{p});
	my ($head, $status) = _try_git('', qw( rev-parse --verify -q HEAD^{commit} ));
	$status == 0 or die diag("HEAD should be a commit") . "\n";
	chomp $head;
	foreach my $busy (qw( MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD )) {
		(undef, $status) = _try_git('', qw( rev-parse --verify -q ), $busy);
		$status == 0
			and die diag("%s should be concluded before -w", $busy) . "\n";
	}

	my $raw = _git('', qw( cat-file commit ), $head);
	my $old = _header($raw);
	my %new = %$old;
	$new{author} =~ s/ \+0000\z/ -0000/ if $zulu->{a};
	if ($keep) {
		$new{committer} =~ s/ \+0000\z/ -0000/ if $zulu->{c};
	} else {
		$new{author} =~ s/ [-+][0-9]{4}\z/ -0000/ if $zulu->{a};
		$new{committer} = _committer($zulu->{c});
		# The new committer line replaces the old one in its encoding.
		if (defined $old->{encoding} && (my $enc = Encode::find_encoding($old->{encoding}))) {
			$new{committer} = $enc->encode(Encode::decode('UTF-8', $new{committer}));
		}
	}
	# A new committer time alone is no reason to rewrite HEAD.
	$self->{rezone} = $new{author} ne $old->{author}
		|| ($zulu->{c} && $old->{committer} !~ / -0000\z/
			&& $new{committer} ne $old->{committer});
	@{$self}{qw( head head_raw header_old new_header )} = ($head, $raw, $old, \%new);
}

# The committer now, where -0000 is UTC and +0000 is a place that agrees with it.
# Git itself always writes +0000.
sub _committer
{
	my ($zulu) = @_;
	my $line = _git_line(qw( var GIT_COMMITTER_IDENT ));
	my $given = $ENV{GIT_COMMITTER_DATE};
	my $utc = $zulu;
	if (!$utc && $line =~ / ([0-9]+) \+0000\z/) {
		$utc = defined $given && length $given ? ($given =~ /-0000\s*\z/)
			: local_zone($1) eq '-0000';
	}
	$line =~ s/ [-+][0-9]{4}\z/ -0000/ if $utc;
	$line;
}

# The mode and blob of a file in the index, or in HEAD
sub _entry
{
	my ($self, $where, $file) = @_;
	my $name = $self->_full_name($file);
	my @entry = split /\0/, $where eq 'index'
		? _git('', qw( ls-files -s -z -- ), _fs($file))
		: _git('', qw( ls-tree -z --full-tree ), $self->{head}, '--', $name);
	@entry or die diag("%q should be in %s", $file, $where eq 'index' ? 'the index' : 'HEAD') . "\n";
	my ($mode, $oid) = $where eq 'index'
		? ($entry[0] =~ /\A([0-7]+) ([0-9a-f]+) 0\t/)
		: ($entry[0] =~ /\A([0-7]+) blob ([0-9a-f]+)\t/);
	defined $mode && $mode =~ /\A100/
		or die diag("%q should be a merged, regular file in %s", $file,
			$where eq 'index' ? 'the index' : 'HEAD') . "\n";
	($mode, $oid);
}

sub do_write
{
	my ($self, @files) = @_;
	my $opt = $self->{opt};
	unless ($opt->{a} || $opt->{w}) {
		return $self->SUPER::do_write(@files);
	}

	# Each place has contents of its own, which may differ.  Compute
	# everything before writing anything.
	$self->read_records if @{ $self->{refs} };
	my @place = ('index', $opt->{w} ? 'HEAD' : ());
	my (@todo, %entry);
	my %seen;
	foreach my $file (grep { !$seen{$_}++ } @files) {
		my $ctx = $self->context($file);
		my $new = $self->transform($ctx);
		if ($new ne $ctx->{bytes}) {
			$self->note_times($file, $file) if $opt->{n};
			push @todo, [ $file, $new ];
		}
		foreach my $where (@place) {
			my ($mode, $oid) = $self->_entry($where, $file);
			my $old = _git('', qw( cat-file blob ), $oid);
			my $blob = $self->context($file, $old);
			$blob->{label} = diag($where eq 'index' ? ':%#q' : 'HEAD:%#q',
				from_bytes($self->_full_name($file)));
			$new = $self->transform($blob);
			push @{ $entry{$where} }, [ $mode, $new, $self->_full_name($file) ] if $new ne $old;
		}
	}

	if ($opt->{n}) {
		my @say = map { diag('%#q', $_->[0]) } @todo;
		push @say, map { diag(':%#q', from_bytes($_->[2])) } @{ $entry{index} || [] };
		push @say, map { diag('HEAD:%#q', from_bytes($_->[2])) } @{ $entry{HEAD} || [] };
		push @say, 'HEAD' if $entry{HEAD} || $self->{rezone};
		$self->print_dry_run(@say);
		return;
	}

	my $commit = $entry{HEAD} || $self->{rezone} ? $self->_new_head($entry{HEAD} || []) : undef;
	my @out = map {
		my ($file, $new) = @$_;
		$self->stage($file, $new, attrs => $file, $opt->{t} ? (mtime => $file) : ());
	} @todo;
	my $lock = $entry{index} ? $self->_lock_index($entry{index}) : undef;

	# From here on, there are only renames.
	_git('', qw( update-ref -m ), $self->_reflog_message(map { $_->[2] } @{ $entry{HEAD} || [] }),
		'HEAD', $commit, $self->{head})
		if defined $commit;
	$_->commit foreach @out;
	if (defined $lock) {
		{
			# The new entries have no stat information yet.  The status only
			# tells whether other files need an update.
			local $ENV{GIT_INDEX_FILE} = $lock;
			_try_git('', qw( update-index -q --refresh ));
		}
		rename $lock, $self->{index}
			or die diag("cannot replace the index: %m") . "\n";
		RdKw::Rev::Ident::Output::forget($lock);
	}
	$self->_report($commit) if defined $commit;
}

sub _reflog_message
{
	my ($self, @name) = @_;
	if (@name) {
		my @q = map { qq_ascii(from_bytes($_)) } @name > 3 ? @name[0 .. 2] : @name;
		return sprintf 'mkident: stamp %d file%s: %s', scalar @name, @name == 1 ? '' : 's',
			@q == 2 ? "$q[0] and $q[1]" : join ', ', @q, @name > 3 ? 'etc.' : ();
	}
	my ($old, $new) = map {
		my $h = $_;
		+{ map { $_ => ($h->{$_} =~ / ([-+][0-9]{4})\z/) ? $1 : '' } qw( author committer ) };
	} @{$self}{qw( header_old new_header )};
	my @who = grep { $old->{$_} ne $new->{$_} } qw( author committer );
	'mkident: change ' . join(' and ', @who) . ' time zone' . (@who > 1 ? 's' : '');
}

# Describe the new HEAD in the way that git commit does.
sub _report
{
	my ($self, $commit) = @_;
	my ($ref, $status) = _try_git('', qw( symbolic-ref -q HEAD ));
	chomp $ref;
	$ref = 'detached HEAD' if $status != 0;
	$ref =~ s/\Arefs\/heads\///;
	my ($head) = split /\n\n/, $self->{head_raw}, 2;
	$ref .= ' (root-commit)' if $head !~ /^parent /m;
	my ($oid, $subject) = split / /, _git_line(qw( log -1 --no-show-signature --no-color
		--encoding=UTF-8 ), '--format=%h %s', $commit, '--'), 2;
	my $s = "[$ref $oid] $subject\n" . _git('', qw( diff-tree --stat --no-color
		--no-ext-diff --no-textconv ), $self->{head}, $commit);
	RdKw::Rev::Ident::App::_print(Encode::encode($self->{ascii} ? 'ascii' : 'UTF-8',
		Encode::decode('UTF-8', $s, Encode::FB_PERLQQ()), Encode::FB_PERLQQ()));
}

# Put new contents in the index that GIT_INDEX_FILE names.
sub _update_index
{
	my (@entry) = @_;
	my $info = '';
	foreach (@entry) {
		my ($mode, $bytes, $name) = @$_;
		chomp(my $oid = _git($bytes, qw( hash-object -w --stdin )));
		$info .= "$mode $oid 0\t$name\0";
	}
	_git($info, qw( update-index -z --index-info ));
}

# Write the new index to index.lock, which also keeps other git commands away.
sub _lock_index
{
	my ($self, $entries) = @_;
	my $lock = "$self->{index}.lock";
	sysopen my $out, $lock, O_WRONLY | O_CREAT | O_EXCL, 0666
		or die diag("cannot lock the index: %m") . "\n";
	RdKw::Rev::Ident::Output::keep_track($lock);
	binmode $out;
	open my $in, '<', $self->{index}
		or die diag("cannot read the index: %m") . "\n";
	binmode $in;
	print $out $self->_read_all($in, 'index') and close $out
		or die diag("cannot write the index: %m") . "\n";
	local $ENV{GIT_INDEX_FILE} = $lock;
	_update_index(@$entries);
	$lock;
}

# Write the commit that replaces HEAD.  git commit-tree cannot write -0000, so
# this edits the commit object.
sub _new_head
{
	my ($self, $entries) = @_;
	my %new = %{ $self->{new_header} };
	if (@$entries) {
		my $index = File::Spec->catfile($self->{git_dir}, "mkident-index.$$.tmp");
		RdKw::Rev::Ident::Output::keep_track($index);
		local $ENV{GIT_INDEX_FILE} = $index;
		_git('', 'read-tree', $self->{head});
		_update_index(@$entries);
		$new{tree} = _git_line('write-tree');
		unlink $index;
		RdKw::Rev::Ident::Output::forget($index);
	}
	my ($head, $body) = split /\n\n/, $self->{head_raw}, 2;
	# A header continues on lines that start with a space.  A signature
	# covers the whole commit, so it is void now.
	$head .= "\n";
	$head =~ s/^gpgsig(?:-sha256)? .*\n(?: .*\n)*//mg;
	$head =~ s/^$_ .*$/$_ $new{$_}/m foreach qw( tree author committer );
	chomp(my $oid = _git("$head\n" . (defined $body ? $body : ''),
		qw( hash-object -t commit -w --stdin )));
	$oid;
}

=head1 SEE ALSO

L<git-mkident(1)>, L<RdKw::Rev::Ident::App>

=cut

1;
