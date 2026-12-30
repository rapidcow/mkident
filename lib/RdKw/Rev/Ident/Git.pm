package RdKw::Rev::Ident::Git;
# $Id: Rev/Ident/Git.pm v0.00_03 2026-12-30 14:38:11 -0000 claude $

use 5.008;
use strict;
use warnings;

use version 0.9913;
our $VERSION = '0.00_03';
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
use RdKw::Rev::Ident qw( from_bytes to_bytes from_epoch local_zone take put );
use RdKw::Rev::Ident::Output;

sub usage
{
	my ($class, $prog) = @_;
	my $common = '[-C codeset]... [-0[octal]] [-e] [-q] [-Z[aci]] [-v var=value]... [-E name]...';
	<<EOF;
usage: $prog $common [-n] [-o -|-o file] [-x|-X keyword]... [-V template]... [--] [file]...
       $prog $common [-o -|-o file] [-nt] [-i|-I keyword[:value]]... [--] [file]...
       $prog $common [-aw] [-npt] [-i|-I keyword[:value]]... [--] [file]...
       $prog -h | -V
EOF
}

sub flags { 'ehnqtawp'; }

sub zulu_flags { ('aci', 'i'); }

# -w alone can still rewrite the time zones of HEAD.
sub is_write
{
	my ($self) = @_;
	$self->SUPER::is_write || (!@{ $self->{refs} } && $self->{opt}->{w});
}

sub default_files
{
	my ($self) = @_;
	!$self->{write} || (grep { !$_->{ref} || !$_->{ref}->{person} } @{ $self->{refs} }) ? '-' : ();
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
	$self->{zulu}->{a} || $self->{zulu}->{c} and !$opt->{w} and $usage->('-Za and -Zc should have -w');
	if ($opt->{a} || $opt->{w}) {
		defined $opt->{o} and $usage->('-o should be used without -a and -w');
		grep { $_ eq '-' } @files
			and $usage->('-a and -w should have named files');
		@files && !@{ $self->{refs} } and $usage->('-w should have -i or -I to modify a file');
	}
	$self->SUPER::check_opts(@files) if @files;

	$self->_find_repository;
	$self->_read_head if $opt->{w};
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

# The author or committer that a variable reads
sub _person
{
	my ($self, $ctx, $name, $who) = @_;
	return _parse_person($self->_ident($who)) if $name eq 'git_ident';
	my $oid = $self->_commit($ctx);
	my $h = $self->{header}->{$oid} ||= _header(_git('', qw( cat-file commit ), $oid));
	_parse_person(_decode_line($h, $h->{$who}));
}

# In the value of git_HEAD, this is the commit that -w modifies.
sub _commit
{
	my ($self, $ctx) = @_;
	$ctx->{head} ? $self->{head} : $self->_last_commit($ctx->{file});
}

# Convert the encoding of a commit to UTF-8, and back.
sub _decode_line
{
	my ($h, $line) = @_;
	my $enc = defined $h->{encoding} ? Encode::find_encoding($h->{encoding}) : undef;
	defined $enc ? Encode::encode('UTF-8', $enc->decode($line)) : $line;
}

sub _encode_line
{
	my ($h, $line) = @_;
	my $enc = defined $h->{encoding} ? Encode::find_encoding($h->{encoding}) : undef;
	defined $enc or return $line;
	my $chars = Encode::decode('UTF-8', $line);
	my $bytes = eval { $enc->encode(my $copy = $chars, Encode::FB_CROAK()); };
	defined $bytes
		or die diag("%q should be in the encoding of the commit, %s", $chars, $h->{encoding}) . "\n";
	$bytes;
}

# What git would write in a commit now, where -0000 is UTC and +0000 is a place
# that agrees with it.  Git itself always writes +0000.
sub _ident
{
	my ($self, $who) = @_;
	$self->{ident}->{$who} ||= do {
		my $line = _git_line('var', "GIT_\U$who\E_IDENT");
		my $given = $ENV{"GIT_\U$who\E_DATE"};
		if ($line =~ / ([0-9]+) \+0000\z/) {
			my $utc = $self->zone(defined $given && length $given
				? ($given =~ /(-0000)\s*\z/) ? $1 : '+0000' : local_zone($1)) eq '-0000';
			$line =~ s/ \+0000\z/ -0000/ if $utc;
		}
		$line;
	};
}

sub _parse_person
{
	my ($line) = @_;
	$line =~ /\A(.*?) ?<([^>]*)> (-?[0-9]+) ([-+][0-9]{4})\z/s
		or die diag("%q should be a name, an address, and a time", from_bytes($line)) . "\n";
	my %p = (line => $line, name => $1, mail => $2, epoch => $3, zone => $4);
	($p{user}) = ($p{mail} =~ /\A([^\@]*)/);
	\%p;
}

# The name and address according to .mailmap
sub _map_person
{
	my ($p) = @_;
	my $s = _git_line('check-mailmap', length $p->{name}
		? "$p->{name} <$p->{mail}>" : "<$p->{mail}>");
	($s =~ /\A(.*?) ?<([^>]*)>\z/s) ? { %$p, name => $1, mail => $2, user => (split /\@/, $2)[0] } : $p;
}

my %LONG = (
	t => 'unixtime', i => 'datetime',
	n => 'name', N => 'Name', e => 'mail', E => 'Mail', l => 'user', L => 'User',
	a => 'author', c => 'committer',
);

# Split `a.t' into `author' and `unixtime'.
sub _split_field
{
	my ($field) = @_;
	my ($who, $f, @more) = map { exists $LONG{$_} ? $LONG{$_} : $_ } split /\./, $field;
	return if @more || $who !~ /\A(?:author|committer)\z/;
	($who, $f);
}

sub variable
{
	my ($self, $ctx, $name, $field) = @_;
	if ($name !~ /\Agit_(?:HEAD|ident)\z/) {
		$self->_need_file($ctx);
		$name eq 'git_name' or return $self->SUPER::variable($ctx, $name, $field);
		return if defined $field;
		return $self->literal($self->_full_name($ctx->{file}), 'path');
	}
	unless (defined $field) {
		return $name eq 'git_HEAD' ? ($self->_commit($ctx), 'chars') : ();
	}

	my ($who, $f) = _split_field($field) or return;
	!defined $f || $f =~ /\A(?:[Nn]ame|[Mm]ail|[Uu]ser|date|time|datetime|unixtime|zone)\z/
		or return;
	my $p = $self->_person($ctx, $name, $who);
	defined $f or return $self->literal($p->{line}, 'words');
	$p = _map_person($p) if $f =~ /\A[A-Z]/;
	$f = lc $f;
	$f =~ /\A(?:name|mail|user)\z/
		or return RdKw::Rev::Ident::App::time_value($p->{epoch}, $p->{zone}, $f);
	$self->literal($p->{$f}, 'words');
}

# A value for git_HEAD has no file, unless one is given.
sub _need_file
{
	my ($self, $ctx) = @_;
	defined $ctx->{file}
		or die "a value that depends on a file should have a file argument\n";
}

sub _bytes
{
	my ($self, $ctx) = @_;
	$self->_need_file($ctx);
	$self->SUPER::_bytes($ctx);
}

# --- assignments to git_HEAD

sub check_assign
{
	my ($self, $ref, $label) = @_;
	$ref->{name} eq 'git_HEAD' && defined $ref->{field}
		or return $self->SUPER::check_assign($ref, $label);
	my ($who, $f) = _split_field($ref->{field});
	defined $who && (!defined $f || $f =~ /\A(?:name|mail|user|date|time|datetime|unixtime|zone)\z/)
		or RdKw::Rev::Ident::App::_usage(diag("%q should be a variable that can be modified", $label));
	$self->{opt}->{w}
		or RdKw::Rev::Ident::App::_usage(diag("%q should have -w", $label));
	$ref->{person} = [ $who, $f ];
}

# Return the author or committer line with a field replaced.
sub _assign_person
{
	my ($line, $f, $slice, $value) = @_;
	my $p;
	if (!defined $f) {
		$value = put(from_bytes($line, 1), 'words', $slice, $value) if defined $slice;
		$p = _parse_person(to_bytes($value));
	} else {
		$p = _parse_person($line);
		if ($f =~ /\A(?:name|mail|user)\z/) {
			my $new = defined $slice
				? put(from_bytes($p->{$f}, 1), 'words', $slice, $value) : $value;
			$new = to_bytes($new);
			$f eq 'user' ? $p->{mail} =~ s/\A[^\@]*/$new/ : ($p->{$f} = $new);
		} else {
			# The fields of a time work as they do in $Id$.
			my $id = RdKw::Rev::Ident->parse('-');
			$id->assign('unixtime', undef, "$p->{epoch} $p->{zone}");
			$id->assign($f, $slice, $value);
			$p->{epoch} = $id->get('unixtime', 0);
			$p->{zone} = $id->get('zone');
		}
	}
	foreach (qw( name mail )) {
		$p->{$_} =~ /[<>\n\0]/
			and die diag("%q should not contain angle brackets, newlines, or NUL",
				from_bytes($p->{$_})) . "\n";
	}
	$p->{epoch} =~ /\A[0-9]+\z/
		or die diag("Unix time %q should be a whole number, and not negative", $p->{epoch}) . "\n";
	"$p->{name} <$p->{mail}> $p->{epoch} $p->{zone}";
}

# The value to assign to git_HEAD.  There is one HEAD, so all files have to agree.
sub _head_value
{
	my ($self, $r, @files) = @_;
	my $value;
	foreach my $file (@files ? @files : undef) {
		my $ctx = $self->context($file);
		$ctx->{head} = 1;
		my $s = $self->_prepare($ctx, $r->{bytes}, 'words');
		$value = $s unless defined $value;
		$s eq $value
			or die diag("the value of %q should be the same for all files", $r->{label}) . "\n";
	}
	$value;
}

# --- writing

sub _read_head
{
	my ($self) = @_;
	my ($head, $status) = _try_git('', qw( rev-parse --verify -q HEAD^{commit} ));
	$status == 0 or die diag("HEAD should be a commit") . "\n";
	chomp $head;
	foreach my $busy (qw( MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD )) {
		(undef, $status) = _try_git('', qw( rev-parse --verify -q ), $busy);
		$status == 0
			and die diag("%s should be concluded before -w", $busy) . "\n";
	}
	my $raw = _git('', qw( cat-file commit ), $head);
	@{$self}{qw( head head_raw header_old )} = ($head, $raw, _header($raw));
}

# Decide on the new author and committer of HEAD.  Variables still read the old
# ones.  -Z comes last, since it is about what is written.
sub _plan_head
{
	my ($self, $refs, @files) = @_;
	my ($zulu, $keep) = ($self->{zulu} || {}, $self->{opt}->{p});
	my $old = $self->{header_old};
	my %new = %$old;
	# An assignment to a part of the committer keeps the other parts.
	$new{committer} = _encode_line($old, $self->_ident('committer'))
		unless $keep || grep { $_->{ref}->{person}->[0] eq 'committer' } @$refs;
	my %assigned;
	foreach my $r (@$refs) {
		my ($who, $f) = @{ $r->{ref}->{person} };
		my $value = $self->_head_value($r, @files);
		my $line = eval {
			_assign_person(_decode_line($old, $new{$who}), $f, $r->{ref}->{slice}, $value);
		} or die diag("%s: %s", $r->{label}, $@);
		$new{$who} = _encode_line($old, $line);
		$assigned{$who} = 1;
	}
	# -p comes after all assignments.
	%new = %$old if $keep;
	foreach my $who (qw( author committer )) {
		$zulu->{ substr $who, 0, 1 } or next;
		$new{$who} =~ s/ \+0000\z/ -0000/;
	}
	# A new committer that nobody asked for is no reason to rewrite HEAD.
	$self->{edit_head} = $new{author} ne $old->{author}
		|| (($assigned{committer} || ($zulu->{c} && $old->{committer} =~ / \+0000\z/))
			&& $new{committer} ne $old->{committer});
	$self->{chose_committer} = $keep || $assigned{committer};
	$self->{new_header} = \%new;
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
	my @head_refs = grep { $_->{ref}->{person} } @{ $self->{refs} };
	$self->{refs} = [ grep { !$_->{ref} || !$_->{ref}->{person} } @{ $self->{refs} } ];
	$self->_plan_head(\@head_refs, @files) if $opt->{w};
	# The files were only there for the values of git_HEAD.
	@files = () unless @{ $self->{refs} };
	my @place = ('index', $opt->{w} ? 'HEAD' : ());
	my (@todo, %entry);
	my %seen;
	foreach my $file (grep { !$seen{$_}++ } @files) {
		my $ctx = $self->context($file);
		my $new = $self->transform($ctx);
		if ($new ne $ctx->{bytes}) {
			$self->note_times($file, $file);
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

	my @say = map { $self->label($_->[0]) } @todo;
	push @say, map { diag(':%#q', from_bytes($_->[2])) } @{ $entry{index} || [] };
	push @say, map { diag('HEAD:%#q', from_bytes($_->[2])) } @{ $entry{HEAD} || [] };
	if ($entry{HEAD} || $self->{edit_head}) {
		push @say, 'HEAD';
		$self->_note_head;
	}
	if ($opt->{n}) {
		$self->report(@say);
		return;
	}

	my $commit = $entry{HEAD} || $self->{edit_head} ? $self->_new_head($entry{HEAD} || []) : undef;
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
	$self->report(@say);
	$self->_report_commit($commit) if defined $commit && !$opt->{q};
}

sub _reflog_message
{
	my ($self, @name) = @_;
	if (@name) {
		my @q = map { qq_ascii(from_bytes($_)) } @name > 3 ? @name[0 .. 2] : @name;
		return sprintf 'mkident: stamp %d file%s: %s', scalar @name, @name == 1 ? '' : 's',
			@q == 2 ? "$q[0] and $q[1]" : join ', ', @q, @name > 3 ? 'etc.' : ();
	}
	my %changed;
	foreach my $who (qw( author committer )) {
		my @part = _changed_parts(map { $_->{$who} } @{$self}{qw( header_old new_header )});
		# As with git commit --amend, a new committer goes without saying.
		@part = grep { $_ eq 'time zone' } @part
			if $who eq 'committer' && !$self->{chose_committer};
		$changed{$who} = \@part if @part;
	}
	my @who = sort keys %changed;
	my @what = map { _and(@{ $changed{$_} }) } @who;
	if (@who == 2 && $what[0] eq $what[1]) {
		return 'mkident: change author and committer ' . _and(map { "${_}s" } @{ $changed{author} });
	}
	'mkident: change ' . _and(map { "$who[$_] $what[$_]" } 0 .. $#who);
}

sub _and
{
	my (@item) = @_;
	@item < 3 ? join(' and ', @item) : join(', ', @item[0 .. $#item - 1]) . ", and $item[-1]";
}

my @PART = ([ name => 'name' ], [ mail => 'email' ], [ epoch => 'time' ], [ zone => 'time zone' ]);

sub _changed_parts
{
	my ($old, $new) = @_;
	return if $old eq $new;
	# Old commits can have broken lines.
	my $p = eval { [ map { _parse_person($_) } $old, $new ]; } or return 'line';
	map { $_->[1] } grep { $p->[0]->{ $_->[0] } ne $p->[1]->{ $_->[0] } } @PART;
}

# Remember what to report about the author and committer.
sub _note_head
{
	my ($self) = @_;
	my $h = $self->{header_old};
	foreach my $who (qw( author committer )) {
		my ($old, $new) = map { from_bytes(_decode_line($h, $_->{$who})) } $h, $self->{new_header};
		push @{ $self->{changes} }, diag('HEAD: %s: %Q -> %Q', $who, $old, $new) if $old ne $new;
	}
}

# Describe the new HEAD in the way that git commit does.
sub _report_commit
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
