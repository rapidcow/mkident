package RdKw::Rev::Ident::App;
# $Id: Rev/Ident/App.pm v0.00_03 2026-12-30 14:38:11 -0000 claude $

use 5.008;
use strict;
use warnings;

use version 0.9913;
our $VERSION = '0.00_03';
$VERSION = version->parse($VERSION);

=head1 NAME

Rev::Ident::App - the mkident command

=head1 SYNOPSIS

    use RdKw::Rev::Ident::App;
    exit RdKw::Rev::Ident::App->main;

=head1 DESCRIPTION

This is the implementation of L<mkident(1)>.  L<RdKw::Rev::Ident::Git> extends
it for L<git-mkident(1)>.

=cut

use Encode ();
use File::Basename qw( basename );
use IO::Handle ();
use Time::HiRes ();

use RdKw::I18N::CodeSets ();
use RdKw::I18N::CodeSets::Functions qw( diag getenv tagmsg to_fs un_argv un_fs );
use RdKw::Rev::Ident qw(
	keywords find_keyword find_keywords
	from_bytes to_bytes escape unescape_unicode
	parse_ref take pick from_epoch local_zone);
use RdKw::Rev::Ident::Output;

sub main
{
	my ($class) = @_;
	my $cs = RdKw::I18N::CodeSets->locale;
	my $prog = basename($0);
	my $status = eval {
		my $offset = $cs->parse_from_argv(\@ARGV);
		_init_std($cs, $prog);
		$prog = basename(un_argv($0, { check => Encode::FB_PERLQQ() }));
		my @args = un_argv(@ARGV, { start => 1 + $offset, prog => undef });
		$class->new(prog => $prog,
			ascii => _is($cs->encoding('stdout'), 'ascii'))->run(@args);
	};
	return $status if defined $status;
	my $err = $@;
	RdKw::Rev::Ident::Output::cleanup();
	my $usage = ref $err ? $$err : undef;
	print STDERR tagmsg($prog => defined $usage ? $usage : $err);
	print STDERR $class->usage($prog) if defined $usage;
	defined $usage ? 2 : 1;
}

sub _is
{
	my ($name, @enc) = @_;
	scalar grep { $name eq Encode::find_encoding($_)->name } @enc;
}

# Identities are UTF-8, or ASCII with escapes, whatever the locale is.
sub _init_std
{
	my ($cs, $prog) = @_;
	$cs->reinitstd(stderr => Encode::FB_PERLQQ());
	foreach my $stdio (qw( stdin stdout )) {
		next if _is($cs->encoding($stdio), qw( ascii UTF-8 utf8 ));
		warn tagmsg($prog => tagmsg(W => diag(
			"%s is always UTF-8 or ASCII; ignoring %s", $stdio, $cs->$stdio)))
			if defined $cs->$stdio;
		$cs->$stdio('UTF-8');
	}
	binmode STDIN;
	binmode STDOUT;
}

sub usage
{
	my ($class, $prog) = @_;
	my $common = '[-C codeset]... [-0[octal]] [-e] [-q] [-Z[i]] [-v var=value]... [-E name]...';
	<<EOF;
usage: $prog $common [-n] [-o -|-o file] [-x|-X keyword]... [-V template]... [--] [file]...
       $prog $common [-o -|-o file] [-nt] [-i|-I keyword[:value]]... [--] [file]...
       $prog -h | -V
EOF
}

# A usage error is thrown as a reference to its message.
sub _usage { my $mesg = shift; die \$mesg; }

sub flags { 'ehnqt'; }

sub new
{
	my ($class, %opt) = @_;
	bless { %opt, sep => "\n", refs => [], opt => {}, vars => {} }, $class;
}

# Parse the options, and return the files.  Options can follow files.  This is not
# Getopt::Long, since -0 works like that of perl.
sub parse_opts
{
	my ($self, @args) = @_;
	my $opt = $self->{opt};
	my $flags = $self->flags;
	my @files;
	while (@args) {
		my $first = shift @args;
		if ($first eq '--') {
			push @files, @args;
			last;
		}
		if ($first eq '--help' || $first eq '--version') {
			$opt->{$first eq '--help' ? 'h' : 'V'} = 1;
			next;
		}
		unless ($first =~ /\A-(.+)\z/s) {
			push @files, $first;
			next;
		}
		my $rest = $1;
		while (length $rest) {
			my $c = substr $rest, 0, 1, '';
			if ($c eq '0') {
				$rest =~ s/\A([0-7]*)//;
				my $digits = $1;
				my $o = length $digits ? oct $digits : 0;
				$o <= 0377 or _usage(diag("-0%s should be at most -0377", $digits));
				$self->{sep} = chr $o;
			} elsif ($c =~ /\A[iIxXVovE]\z/) {
				my $arg = $rest;
				$rest = '';
				if (!length $arg) {
					# No keyword starts with a dash, so -X, -V, -i, and -I may
					# come without one.
					if (@args && ($args[0] !~ /\A-/ || $c =~ /\A[xovE]\z/)) {
						$arg = shift @args;
					} elsif ($c =~ /\A[xovE]\z/) {
						_usage("-$c should have an argument");
					}
				}
				if ($c eq 'o') {
					length $arg or _usage('-o should have a file name');
					$opt->{o} = $arg;
				} elsif ($c eq 'v') {
					my ($name, $value) = ($arg =~ /\A(\w+)=(.*)\z/s)
						or _usage(diag("-v %q should be a name, `=', and a value", $arg));
					$self->{vars}->{$name} = $value;
				} elsif ($c eq 'E') {
					$arg =~ /\A\w+\z/
						or _usage(diag("-E %q should be the name of a variable", $arg));
					my $value = getenv($arg);
					defined $value
						or die diag("the environment should have the variable %q", $arg) . "\n";
					$self->{vars}->{"env_$arg"} = $value;
				} elsif ($c eq 'V' && !length $arg) {
					$opt->{V} = 1;
				} else {
					push @{ $self->{refs} }, [ $c, $arg ];
				}
			} elsif ($c eq 'C') {
				_usage('-C should come before all other arguments');
			} elsif ($self->parse_flag($c, \$rest)) {
				next;
			} elsif (index($flags, $c) >= 0) {
				$opt->{$c} = 1;
			} else {
				_usage(diag("unknown option %q", "-$c"));
			}
		}
	}
	@files;
}

# -Z takes nothing but the letters glued to it.
sub parse_flag
{
	my ($self, $c, $rest) = @_;
	return 0 unless $c eq 'Z';
	my ($letters, $default) = $self->zulu_flags;
	my $who = length $$rest ? $$rest : $default;
	$$rest = '';
	$who =~ /\A[$letters]+\z/
		or _usage(diag("-Z %q should be one or more of these letters: %s", $who, $letters));
	$self->{zulu}->{$_} = 1 foreach split //, $who;
	1;
}

# The letters that -Z accepts, and what it means without any
sub zulu_flags { ('i', 'i'); }

sub run
{
	my ($self, @args) = @_;
	my @files = $self->parse_opts(@args);
	my $opt = $self->{opt};
	if ($opt->{h}) {
		_print(Encode::encode('UTF-8', $self->usage($self->{prog})));
		return 0;
	}
	if ($opt->{V}) {
		_print(Encode::encode('UTF-8', "$self->{prog} $VERSION") . $self->{sep});
		return 0;
	}

	my @refs = @{ $self->{refs} };
	my @write = grep { $_->[0] =~ /\A[iI]\z/ } @refs;
	@write && @write < @refs
		and _usage('-x, -X, and -V should be used without -i and -I');
	@refs > 1 && grep { $_->[1] eq '' } @refs
		and _usage('an empty keyword should be the only one');
	$self->{write} = $self->is_write;
	@refs or @refs = $self->{write} ? () : [ 'X', '' ];
	my $all = @refs && $refs[0]->[1] eq '';
	$self->{all} = $all;
	$self->{refs} = [ map { $self->_parse_keyword(@$_) } @refs ];

	@files or @files = $self->default_files;
	foreach (@files) {
		length or _usage('a file name should not be empty');
	}
	(grep { $_ eq '-' } @files) > 1
		and _usage('the standard input should be read once');
	$all && @files > 1
		and _usage('an empty keyword should have only one file');
	$self->check_opts(@files);
	$self->{write} ? $self->do_write(@files) : $self->do_read(@files);
	0;
}

sub is_write { scalar grep { $_->[0] =~ /\A[iI]\z/ } @{ $_[0]->{refs} }; }

sub default_files { '-'; }

sub check_opts
{
	my ($self, @files) = @_;
	my $opt = $self->{opt};
	if ($self->{write}) {
		defined $opt->{o} && @files > 1
			and _usage('-o should have only one file to modify');
		$self->{all} && $files[0] eq '-'
			and _usage('the file should have a name, since the values come from the standard input');
	}
	if ($opt->{n} && $self->{write}) {
		(defined $opt->{o} ? $opt->{o} eq '-' : grep { $_ eq '-' } @files)
			and _usage('-n should have an output file');
	}
	if ($opt->{t}) {
		$self->{write} or _usage('-t should have -i or -I');
		defined $opt->{o} && $opt->{o} eq '-'
			and _usage('-t should have an output file');
		grep { $_ eq '-' } @files
			and _usage('-t should have named input files');
	}
}

sub _parse_keyword
{
	my ($self, $flag, $arg) = @_;
	my %r = (flag => $flag, label => $arg);
	return \%r if $arg eq '';
	if ($flag eq 'V') {
		$r{template} = $arg;
		return \%r;
	}
	if ($self->{write}) {
		# A slice has colons too.
		($r{label}, $r{value}) = ($arg =~ /\A([^:\[]*(?:\[[^\]]*\])?)(?::(.*))?\z/s)
			or _usage(diag("%q should be a keyword", $arg));
	}
	my $ref = parse_ref($r{label})
		or _usage(diag("%q should be a keyword", $r{label}));
	if (!$ref->{keyword} || defined $ref->{range}) {
		$self->{write} or _usage(diag("%q should be a keyword; -V %q prints a variable",
			$arg, "\${$arg}"));
		$self->check_assign($ref, $r{label});
	} else {
		defined $ref->{field} && !RdKw::Rev::Ident->kind($ref->{field})
			and _usage(diag("unknown field %q", $r{label}));
		defined $ref->{slice} && !defined $ref->{field}
			and _usage(diag("%q should name a field before the slice", $r{label}));
	}
	# -x prints all keywords with this name, and -i modifies the first.
	$ref->{range} = ',' unless $self->{write};
	+{ %r, ref => $ref };
}

# Variables are read-only here.
sub check_assign
{
	my ($self, $ref, $label) = @_;
	_usage(diag("%q should be a keyword, since this variable is read-only", $label));
}

# --- input

sub _slurp
{
	my ($self, $file) = @_;
	return '' if $file eq '/dev/null';
	return $self->_read_all(\*STDIN, $file) if $file eq '-';
	open my $fh, '<', to_fs($file, { prog => undef })
		or die diag("cannot read %q: %m", $file) . "\n";
	-d $fh and die diag("cannot read %q: it should be a file", $file) . "\n";
	binmode $fh;
	$self->_read_all($fh, $file);
}

# This is sysread, since _record cannot use a buffer.
sub _read_all
{
	my ($self, $fh, $file) = @_;
	my $bytes = '';
	while (1) {
		my $n = sysread $fh, $bytes, 65536, length $bytes;
		next if !defined $n && $!{EINTR};
		defined $n or die diag("cannot read %q: %m", $file) . "\n";
		$n or last;
	}
	$bytes;
}

# What is being read: a file name, and its contents once something needs them
sub context
{
	my ($self, $file, $bytes) = @_;
	+{ file => $file, bytes => $bytes };
}

sub _bytes
{
	my ($self, $ctx) = @_;
	unless (defined $ctx->{bytes}) {
		# Reading the file can change its access time.
		$self->_stat($ctx->{file});
		$ctx->{bytes} = $self->_slurp($ctx->{file});
	}
	$ctx->{bytes};
}

# The status of a file from before it is read or written
sub _stat
{
	my ($self, $file) = @_;
	$self->{stat}->{$file} ||= do {
		my @st = $file eq '-' ? stat STDIN : stat to_fs($file, { prog => undef });
		@st or die diag("cannot read %q: %m", $file) . "\n";
		\@st;
	};
}

# --- values

# The value and kind of bytes that are not in the escaped form
sub literal
{
	my ($self, $bytes, $kind) = @_;
	(escape(from_bytes($bytes, 1), $kind, $self->{ascii}), $kind);
}

# With -Zi, a local zone with offset 0 is UTC, whatever it is called.
sub zone
{
	my ($self, $zone) = @_;
	$self->{zulu}->{i} && $zone eq '+0000' ? '-0000' : $zone;
}

# The value and kind of a field of a time, or nothing if there is no such field
sub time_value
{
	my ($epoch, $zone, $field) = @_;
	return ("$epoch $zone", 'words') if $field eq 'unixtime';
	return ($zone, 'atom') if $field eq 'zone';
	return unless $field =~ /\A(?:date|time|datetime)\z/;
	my ($date, $time) = from_epoch($epoch, $zone);
	$field eq 'date' ? ($date, 'atom') : $field eq 'time' ? ($time, 'atom')
		: ("$date $time $zone", 'words');
}

my %STAT = (size => 7, atime => 8, mtime => 9, ctime => 10);

# The value and kind of a variable, or nothing if there is no such variable
sub variable
{
	my ($self, $ctx, $name, $field) = @_;
	return unless $name eq '_';
	if (defined $field) {
		my ($what, $f) = split /\./, $field, 2;
		exists $STAT{$what} or return;
		my $n = $self->_stat($ctx->{file})->[$STAT{$what}];
		return defined $f ? () : ($n, 'atom') if $what eq 'size';
		return time_value($n, $self->zone(local_zone($n)),
			defined $f ? $f : 'unixtime');
	}
	$self->literal(Encode::encode('UTF-8', $ctx->{file}), 'path');
}

# The value of a reference in the escaped form.  A NUL separates values that go to
# separate records.
sub value
{
	my ($self, $ctx, $ref, $label) = @_;
	my ($name, $field, $slice) = @{$ref}{qw( name field slice )};
	my ($vars, $who) = ($self->{vars}, $name);
	my @value;
	if (defined $ref->{var} && exists $vars->{ $ref->{var} }) {
		@value = $vars->{ $ref->{var} };
	} elsif (!$ref->{keyword}) {
		my ($value, $kind) = $self->variable($ctx, $name, $field);
		defined $value or die diag("unknown variable %q", $label) . "\n";
		return take($value, $kind, $slice);
	} elsif (exists $vars->{$name}) {
		@value = $self->_pick($ref, $label, $vars->{$name});
	}
	if (@value) {
		$_ = from_bytes(Encode::encode('UTF-8', $_), 1) foreach @value;
	} else {
		defined $slice && !defined $field
			and die diag("%q should name a field before the slice", $label) . "\n";
		@value = map { from_bytes($_->{value}) }
			$self->_pick($ref, $label, $self->_find($ctx, $name));
		$who = diag("%q: %s", $ctx->{file}, $name);
	}
	s/\0/\\000/g foreach @value;
	if (defined $field) {
		$_ = _field($_, $who, $field, $slice) foreach @value;
	} elsif (defined $slice) {
		$_ = take($_, 'words', $slice) foreach @value;
	}
	my $glue = defined $ref->{range} && $ref->{range} =~ /:/ ? ' ' : "\0";
	$self->_escape_records(join $glue, @value);
}

# The values that Id, Id1, or Id0,-1 selects
sub _pick
{
	my ($self, $ref, $label, @item) = @_;
	my $range = $ref->{range};
	return $item[0] unless defined $range;
	my @found = pick($range, @item);
	@found || $range =~ /[,:]/
		or die diag("%q should have an index below %d", $label, scalar @item) . "\n";
	@found;
}

sub _escape_records
{
	my ($self, $s) = @_;
	join "\0", map { escape($_, 'words', $self->{ascii}) } split /\0/, $s, -1;
}

sub _field
{
	my ($value, $label, $field, $slice) = @_;
	my $id = eval { RdKw::Rev::Ident->parse($value) }
		or die "$label: $@";
	$id->get($field, $slice);
}

sub _find
{
	my ($self, $ctx, $name) = @_;
	my @found = find_keywords($self->_bytes($ctx), $name)
		or die diag("%q should have the keyword %s", $ctx->{file}, "\$$name\$") . "\n";
	wantarray ? @found : $found[0];
}

sub interpolate
{
	my ($self, $ctx, $s) = @_;
	$s =~ s/\0/\\000/g;
	$s =~ s/\$\{([^{}]*)(\}?)/$self->_expand($ctx, $1, $2)/ge;
	$s;
}

sub _expand
{
	my ($self, $ctx, $expr, $end) = @_;
	length $end or die diag("%q should end with a brace", "\${$expr") . "\n";
	return '\\044' if $expr eq '$';
	my $ref = parse_ref($expr)
		or die diag("%q should be a keyword or a variable", "\${$expr}") . "\n";
	$self->value($ctx, $ref, $expr);
}

# --- access mode

sub do_read
{
	my ($self, @files) = @_;
	my @records;
	foreach my $file (@files) {
		my $ctx = $self->context($file);
		if ($self->{all}) {
			foreach my $k (keywords($self->_bytes($ctx))) {
				my $value = escape(from_bytes($k->{value}), 'words', $self->{ascii});
				push @records, $self->_format_record($self->{refs}->[0], $k->{key}, $value);
			}
			next;
		}
		foreach my $r (@{ $self->{refs} }) {
			my $value;
			if (defined $r->{template}) {
				$value = $self->_escape_records($self->interpolate($ctx, $r->{template}));
			} else {
				$value = $self->value($ctx, $r->{ref}, $r->{label});
			}
			push @records, $self->_format_record($r, $r->{label}, $value);
		}
	}
	my $out = join '', map { $_ . $self->{sep} } @records;

	my $opt = $self->{opt};
	if (defined $opt->{o} && $opt->{o} ne '-') {
		my $say = $self->label($opt->{o});
		$self->stage($opt->{o}, $out)->commit unless $opt->{n};
		$self->report($say);
		return;
	}
	_print($out);
}

sub _format_record
{
	my ($self, $r, $label, $value) = @_;
	map { $self->_format_one($r, $label, $_) } length $value ? split(/\0/, $value, -1) : '';
}

sub _format_one
{
	my ($self, $r, $label, $value) = @_;
	my $s = $self->{opt}->{e} ? to_bytes($value) : Encode::encode('UTF-8', $value);
	$s = Encode::encode('UTF-8', $label) . ": $s" if $r->{flag} eq 'X';
	index($s, $self->{sep}) < 0
		or die diag("the value of %q should not contain the separator \\%03o",
			$label, ord $self->{sep}) . "\n";
	$s;
}

sub _print
{
	my ($bytes) = @_;
	(print STDOUT $bytes) && defined STDOUT->flush
		or die diag("cannot write the standard output: %m") . "\n";
}

sub stage
{
	my ($self, $file, $bytes, %opt) = @_;
	foreach (qw( attrs mtime )) {
		$opt{$_} = to_fs($opt{$_}, { prog => undef }) if defined $opt{$_};
	}
	RdKw::Rev::Ident::Output->stage(to_fs($file, { prog => undef }), $bytes,
		name => $file, %opt);
}

# --- modify mode

# Read one record, byte by byte, since what follows may be for someone else:
# the file to modify, or the next command.  The end of the input can end the
# last record, unless it is empty.
sub _read_record
{
	my ($self) = @_;
	return undef if $self->{eof};
	my $s = '';
	while (1) {
		my $n = sysread STDIN, my $c, 1;
		next if !defined $n && $!{EINTR};
		defined $n or die diag("cannot read the standard input: %m") . "\n";
		$n or last;
		return $s if $c eq $self->{sep};
		$s .= $c;
	}
	$self->{eof} = 1;
	length $s ? $s : undef;
}

# Read what -i and -I need from the standard input.  Every file gets the same
# values.
sub read_records
{
	my ($self) = @_;
	if ($self->{all}) {
		my $in = $self->_read_all(\*STDIN, '-');
		my @records = split /\Q$self->{sep}\E/, $in, -1;
		# What follows the last separator is no record if it is empty.
		pop @records if @records && $records[-1] eq '';
		$self->{records} = \@records;
		return;
	}
	foreach my $r (@{ $self->{refs} }) {
		if (defined $r->{value}) {
			$r->{bytes} = Encode::encode('UTF-8', $r->{value});
			next;
		}
		my $s = $self->_read_record;
		defined $s or die diag("the standard input should have a value for %q", $r->{label}) . "\n";
		$r->{bytes} = $self->_unlabel($r, $r->{label}, $s);
	}
}

sub _unlabel
{
	my ($self, $r, $label, $s) = @_;
	return $s unless $r->{flag} eq 'I';
	$s =~ s/\A\Q$label\E:[ \t]*//
		or die diag("%q should start with %q", from_bytes($s), "$label:") . "\n";
	$s;
}

# A value as it is written in a file
sub _prepare
{
	my ($self, $ctx, $bytes, $kind) = @_;
	$bytes =~ s/\A[ \t]+//;
	$bytes =~ s/[ \t]+\z//;
	my $e = $self->{opt}->{e};
	my $s = from_bytes($bytes, $e);
	unless ($e) {
		$s = $self->interpolate($ctx, $s);
		my $sep = $self->{sep};
		$sep = sprintf '\\%03o', ord $sep unless $sep =~ /\A[ \t!-\[\]-~]\z/;
		$s =~ s/\0/$sep/g;
		$s = unescape_unicode($s);
	}
	escape($s, $kind, $self->{ascii});
}

# The new contents of a file.  Interpolation sees the old contents.
sub transform
{
	my ($self, $ctx) = @_;
	my $bytes = $self->_bytes($ctx);
	my @found;
	if ($self->{all}) {
		@found = keywords($bytes);
		my @records = @{ $self->{records} };
		@records == @found
			or die diag("the standard input should have as many values as %q has keywords (%d); it has %d",
				$ctx->{file}, scalar @found, scalar @records) . "\n";
		foreach my $k (@found) {
			my $s = $self->_unlabel($self->{refs}->[0], $k->{key}, shift @records);
			$k->{new} = $self->_prepare($ctx, $s, 'words');
		}
	} else {
		my %found;
		foreach my $r (@{ $self->{refs} }) {
			my ($name, $field, $slice) = @{ $r->{ref} }{qw( name field slice )};
			my $k = $found{$name} ||= scalar $self->_find($ctx, $name);
			my $kind = defined $field && $field eq 'name' ? 'path' : 'words';
			my $value = $self->_prepare($ctx, $r->{bytes}, $kind);
			if (defined $field) {
				my $old = defined $k->{new} ? $k->{new} : from_bytes($k->{value});
				my $id = eval {
					RdKw::Rev::Ident->parse($old)->assign($field, $slice, $value);
				} or die diag("%q: %s: %s", $ctx->{file}, $r->{label}, $@);
				$value = $id->format;
			}
			$k->{new} = $value;
		}
		@found = sort { $a->{start} <=> $b->{start} } values %found;
	}
	$self->_note_changes($ctx, @found);
	foreach my $k (reverse @found) {
		my $new = Encode::encode('UTF-8', $k->{new});
		substr($bytes, $k->{start}, $k->{length},
			"\$$k->{key}: " . (length $new ? "$new " : '') . '$');
	}
	$bytes;
}

sub do_write
{
	my ($self, @files) = @_;
	my $opt = $self->{opt};
	$self->read_records;
	my (@todo, @say, $stdout);
	foreach my $file (@files) {
		my $ctx = $self->context($file);
		my $new = $self->transform($ctx);
		my $to = defined $opt->{o} ? $opt->{o} : $file;
		if ($to eq '-') {
			$stdout = $new;
			next;
		}
		# There is nothing to do, unless this makes a copy.
		next if !defined $opt->{o} && $new eq $ctx->{bytes};
		$self->note_times($file, $to);
		push @say, $self->label($to);
		push @todo, $self->stage($to, $new,
			$file ne '-' ? (attrs => $file) : (),
			$opt->{t} ? (mtime => $file) : ()) unless $opt->{n};
	}
	$_->commit foreach @todo;
	defined $stdout ? _print($stdout) : $self->report(@say);
}

# Remember what to report about the values.  Another copy of the same file with
# the same change is not worth a line.
sub _note_changes
{
	my ($self, $ctx, @found) = @_;
	my $label = defined $ctx->{label} ? $ctx->{label} : diag('%#q', $ctx->{file});
	foreach my $k (@found) {
		my $old = from_bytes($k->{value});
		next if $old eq $k->{new};
		my $change = diag('%s: %Q -> %Q', $k->{key}, $old, $k->{new});
		next if $self->{noted}->{ $ctx->{file} }->{$change}++;
		push @{ $self->{changes} }, "$label: $change";
	}
}

# A file that will be written, and the file that a symbolic link points to
sub label
{
	my ($self, $file) = @_;
	my $path = to_fs($file, { prog => undef });
	my $to = RdKw::Rev::Ident::Output::follow($path, $file);
	$to eq $path ? diag('%#q', $file)
		: diag('%#q -> %#q', $file, un_fs($to, { prog => undef, check => Encode::FB_PERLQQ() }));
}

# Remember the times of $to before it is written.  The new times are there once
# it is written.  With -n, they are the current time, or with -t, those of $file.
sub note_times
{
	my ($self, $file, $to) = @_;
	my $path = to_fs($to, { prog => undef });
	my @old = Time::HiRes::stat($path);
	# A device is written directly, and the system sets its times.
	return if @old && !-f $path;
	my @new;
	if ($self->{opt}->{n}) {
		my $now = $self->{now} ||= Time::HiRes::time();
		@new = $self->{opt}->{t} ? (Time::HiRes::stat(to_fs($file, { prog => undef })))[8, 9]
			: ($now, $now);
	}
	push @{ $self->{changes} }, sub {
		@new = (Time::HiRes::stat($path))[8, 9] unless @new;
		map {
			my ($old, $new) = map { _format_time($_) } $old[8 + $_], $new[$_];
			$old eq $new ? () : diag('%#q: %s: %#Q -> %#Q', $to, ('_.atime', '_.mtime')[$_], $old, $new);
		} 0, 1;
	};
}

sub _format_time
{
	my ($t) = @_;
	defined $t or return '';
	(my $s = sprintf '%.6f', $t) =~ s/\.?0+\z//;
	$s;
}

# Print what was written, or with -n, what would be.
sub report
{
	my ($self, @files) = @_;
	my $opt = $self->{opt};
	return if $opt->{q};
	my $did = $opt->{n} ? 'Would write' : 'Wrote';
	my @line = map { ref $_ ? $_->() : $_ } @{ $self->{changes} || [] };
	push @line, map { "$did $_" } @files;
	_print(join '', map { Encode::encode('UTF-8', "$_\n") } @line);
}

=head1 SEE ALSO

L<mkident(1)>, L<RdKw::Rev::Ident>, L<RdKw::Rev::Ident::Output>

=cut

1;
