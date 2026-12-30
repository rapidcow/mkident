package RdKw::Rev::Ident;
# $Id: Rev/Ident.pm v0.00_03 2026-12-30 14:38:11 -0000 claude $

use 5.008;
use strict;
use warnings;

use version 0.9913;
our $VERSION = '0.00_03';
$VERSION = version->parse($VERSION);

use Exporter ();
our @ISA = qw( Exporter );

=head1 NAME

Rev::Ident - file revision identity

=head1 SYNOPSIS

    use RdKw::Rev::Ident qw( find_keyword );

    my $k = find_keyword($bytes, 'Id') or die;
    my $id = RdKw::Rev::Ident->parse($k->{value});
    $id->assign('datetime', undef, '2026-12-29T08:35:28Z');
    print $id->get('unixtime'), "\n";
    print $id->format, "\n";

=head1 DESCRIPTION

This module finds C<$Keyword: value $> strings in a file, and reads and
modifies the fields of a value.  L<mkident(1)> describes the fields.

A value is a character string in its I<escaped form>: the form that it has in
a file, where C<\ooo> is a byte in octal.  Bytes that are not UTF-8 are escaped
when a value is read.

=head1 FUNCTIONS

=over

=item B<keywords>( I<bytes> )

The C<$Keyword: value $> strings of a file, in order, each a hash of C<key>,
C<value>, and the C<start> and C<length> of the whole string in I<bytes>.
As with L<ident(1)>, white space must surround the value.  This excludes shell
code such as C<$HOME:$PATH>.

=item B<find_keyword>( I<bytes>, I<key> )

The first string with that keyword, or undef.  This also finds the
unexpanded forms C<$Keyword$> and C<$Keyword:$>.

=item B<find_keywords>( I<bytes>, I<key> )

All strings that B<find_keyword> could find, in order.

=item B<from_bytes>( I<bytes>[, I<literal>] )

Decode UTF-8, and escape each byte that is not part of a valid character.
If I<literal> is true, a backslash in I<bytes> does not start an escape, so it
is itself escaped where it would seem to.

=item B<to_bytes>( I<value> )

The bytes that an escaped form stands for.

=item B<escape>( I<value>, I<kind>, I<ascii> )

Escape control characters, C<$>, and Unicode spaces.  A I<kind> of C<path>
also escapes spaces and tabs.  If I<ascii> is true, escape all non-ASCII
characters as well.

=item B<unescape_unicode>( I<value> )

Decode the escapes that make up non-ASCII characters.  ASCII escapes are kept.

=item B<parse_ref>( I<string> )

Split C<NAME.FIELD[SLICE]> into a hash of C<name>, C<field>, and C<slice>.
If I<NAME> consists of letters, an index or a range can follow it (C<Id1>, C<Id0,-1>).
This is C<range>.  C<var> is the whole name, digits included, if it can be that of a
variable.  Return undef if the string is malformed.

=item B<take>( I<value>, I<kind>, I<slice> )

The part of a value that I<slice> (C<1:-1>) selects.  The I<kind> is
C<path>, C<words>, or C<chars>.  With a comma (C<0,2>), the parts are separated
by NUL characters.  The empty slice and C<:> normalize a path: they remove empty
parts and C<.>, and each C<..> with the part before it.

=item B<pick>( I<slice>, I<item>... )

The items that I<slice> selects.

=item B<put>( I<value>, I<kind>, I<slice>, I<new> )

The value with that part replaced.

=item B<epoch>( I<date>, I<time>, I<zone> )

=item B<from_epoch>( I<epoch>, I<zone> )

Convert to a Unix time, and back to a date and a time.

=item B<local_zone>( I<epoch> )

The local time zone at that time.  This is C<-0000> if the zone is called
C<UTC> or C<UCT>, and C<+0000> for any other zone that agrees with UTC.

=back

=head1 METHODS

=over

=item I<class>->B<parse>( I<value> )

Parse a value.  Missing fields take their default values.

=item I<id>->B<get>( I<field>[, I<slice>] )

=item I<id>->B<assign>( I<field>, I<slice>, I<value> )

Read or modify a field.  An undef I<slice> means the whole field.

=item I<id>->B<format>

The value to write in the file.

=item I<class>->B<kind>( I<field> )

The kind of a field (see B<take>), C<atom> if it cannot be sliced, or undef if
there is no such field.

=back

=cut

use Encode ();
use POSIX ();

use RdKw::I18N::CodeSets ();
use RdKw::I18N::CodeSets::Functions qw( diag );

our @EXPORT_OK = qw(
	keywords find_keyword find_keywords
	from_bytes to_bytes escape unescape_unicode
	parse_ref take pick put epoch from_epoch local_zone);

my $OCTAL = qr/\\([0-3][0-7][0-7])/;

my %KIND = (
	name => 'path', version => 'atom',
	date => 'atom', time => 'atom', zone => 'atom',
	text => 'words', user => 'atom',
	datetime => 'words', unixtime => 'words',
);

my $DATE = qr/[0-9]{4}(?:-[0-9]{2}-[0-9]{2}|\/[0-9]{2}\/[0-9]{2})/;
my $TIME = qr/[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]{1,9})?/;
my $ZONE = qr/Z|[-+][0-9]{2}(?::?[0-9]{2})?/;

sub keywords
{
	my ($bytes) = @_;
	my @found;
	while ($bytes =~ /\$([A-Za-z]+):[ \t](?:([^\$\n]*)[ \t])?\$/g) {
		push @found, {
			key => $1,
			value => _strip(defined $2 ? $2 : ''),
			start => $-[0],
			length => $+[0] - $-[0],
		};
	}
	@found;
}

sub find_keyword { (find_keywords(@_))[0]; }

sub find_keywords
{
	my ($bytes, $key) = @_;
	my @found;
	while ($bytes =~ /\$\Q$key\E(?::(?:[ \t]([^\$\n]*))?)?\$/g) {
		push @found, {
			key => $key,
			value => _strip(defined $1 ? $1 : ''),
			start => $-[0],
			length => $+[0] - $-[0],
		};
	}
	@found;
}

sub _strip
{
	my ($s) = @_;
	$s =~ s/\A[ \t]+//;
	$s =~ s/[ \t]+\z//;
	$s;
}

sub _octal { join '', map { sprintf '\\%03o', $_ } @_; }

sub from_bytes
{
	my ($bytes, $literal) = @_;
	$bytes =~ s/\\(?=[0-3][0-7][0-7])/\\134/g if $literal;
	Encode::decode('UTF-8', $bytes, \&_octal);
}

sub to_bytes
{
	my ($value) = @_;
	my $bytes = Encode::encode('UTF-8', $value);
	$bytes =~ s/$OCTAL/chr oct $1/ge;
	$bytes;
}

sub _escape_char { _octal(unpack 'C*', Encode::encode('UTF-8', $_[0])); }

sub escape
{
	my ($s, $kind, $ascii) = @_;
	if ($kind eq 'path') {
		$s =~ s/([\x00-\x20\$\x7f])/_escape_char($1)/ge;
	} else {
		$s =~ s/([\x00-\x08\x0a-\x1f\$\x7f])/_escape_char($1)/ge;
	}
	if ($ascii) {
		$s =~ s/([^\x00-\x7f])/_escape_char($1)/ge;
	} else {
		$s =~ s/((?![\x00-\x7f])[\p{Cc}\p{Space}\x{2028}\x{2029}])/_escape_char($1)/ge;
	}
	$s;
}

# An ASCII escape is kept: `\040' is part of a file name, but a space ends
# one, and a decoded digit could complete another escape.
sub unescape_unicode
{
	my ($s) = @_;
	$s =~ s{((?:\\[23][0-7][0-7])+)}{
		(my $run = $1) =~ s/$OCTAL/chr oct $1/ge;
		from_bytes($run);
	}ge;
	$s;
}

sub parse_ref
{
	my ($s) = @_;
	my $rest = qr/((?:\.[A-Za-z]+)*)(?:\[([^\[\]]*)\])?/;
	my %r;
	if ($s =~ /\A([A-Za-z]+)([-+]?[0-9]+)?([,:](?:[-+]?[0-9]+)?)?$rest\z/) {
		my ($name, $index, $to) = ($1, $2, $3);
		@r{qw( name field slice )} = ($name, $4, $5);
		$r{keyword} = 1;
		$r{range} = join '', grep { defined } $index, $to if defined $index || defined $to;
		$r{var} = $name . (defined $index ? $index : '') unless defined $to;
	} elsif ($s =~ /\A(\w+)$rest\z/) {
		@r{qw( name field slice )} = ($1, $2, $3);
		$r{var} = $r{name};
	} else {
		return undef;
	}
	$r{field} =~ s/\A\.//;
	$r{field} = undef unless length $r{field};
	\%r;
}

# The offset and count of a slice in a list of $n items.  $open is true if the
# slice has no upper bound, and $one if it is an index.  `-0' is $n.  The end is
# excluded after a colon, as in Python, and included after a comma, as in sed.
sub _range
{
	my ($slice, $n) = @_;
	my $at = sub {
		my ($i) = @_;
		($i =~ /\A-(.*)/) ? $n - $1 : 0 + $i;
	};
	return (0, $n, 1, 0) if $slice eq '';
	if ($slice =~ /\A[-+]?[0-9]+\z/) {
		my $i = $at->($slice);
		return ($i, $i >= 0 && $i < $n ? 1 : 0, 0, 1);
	}
	$slice =~ /\A([-+]?[0-9]+)?([:,])([-+]?[0-9]+)?\z/
		or die diag("%q should be an index or a slice", "[$slice]") . "\n";
	my ($from, $sep, $to) = ($1, $2, $3);
	my $open = !defined $to;
	$from = defined $from ? $at->($from) : 0;
	$to = defined $to ? $at->($to) + ($sep eq ',' ? 1 : 0) : $n;
	foreach ($from, $to) {
		$_ = 0 if $_ < 0;
		$_ = $n if $_ > $n;
	}
	($from, $to > $from ? $to - $from : 0, $open, 0);
}

sub _split
{
	my ($s, $kind) = @_;
	$kind eq 'path' ? split(/\//, $s, -1)
		: $kind eq 'chars' ? split(//, $s)
		: split(/[ \t]+/, _strip($s));
}

# This does not look at the file system, so `link/..' becomes `.'.  POSIX gives
# a meaning to exactly two leading slashes.
sub _normpath
{
	my ($s) = @_;
	return '' if $s eq '';
	my ($root) = ($s =~ m{\A(//(?!/)|/?)});
	my @part;
	foreach my $p (split /\/+/, $s) {
		next if $p eq '' || $p eq '.';
		if ($p ne '..' || (@part ? $part[-1] eq '..' : !length $root)) {
			push @part, $p;
		} else {
			pop @part;
		}
	}
	my $path = $root . join '/', @part;
	length $path ? $path : '.';
}

my %GLUE = ( path => '/', chars => '', words => ' ' );

sub pick
{
	my ($slice, @item) = @_;
	my ($from, $n) = _range($slice, scalar @item);
	$n ? @item[$from .. $from + $n - 1] : ();
}

sub take
{
	my ($s, $kind, $slice) = @_;
	return $s unless defined $slice;
	exists $GLUE{$kind} or die diag("[%s] should follow a field with parts", $slice) . "\n";
	return _normpath($s) if $kind eq 'path' && $slice =~ /\A:?\z/;
	join $slice =~ /,/ ? "\0" : $GLUE{$kind}, pick($slice, _split($s, $kind));
}

sub put
{
	my ($s, $kind, $slice, $new) = @_;
	$new = _normpath($new) if $kind eq 'path' && $slice =~ /\A:?\z/;
	my @part = _split($s, $kind);
	my ($from, $n, undef, $one) = _range($slice, scalar @part);
	# The first and the last word of an empty text are the word to add.
	$from = 0 if $one && !@part && $from == -1;
	$from >= 0 && $from <= @part
		or die diag("index %q should be in range", "[$slice]") . "\n";
	my @new = _split($new, $kind);
	$one && @new > 1
		and die diag("%q should be a single part for index %q", $new, "[$slice]") . "\n";
	splice @part, $from, $n, @new;
	join $GLUE{$kind}, @part;
}

# Days since 1970-01-01 in the proleptic Gregorian calendar, and back.  Years
# start in March, so that a leap day comes last.
sub _days
{
	my ($y, $m, $d) = @_;
	$y-- if $m <= 2;
	my $era = POSIX::floor($y / 400);
	my $yoe = $y - $era * 400;
	my $doy = int((153 * ($m + ($m > 2 ? -3 : 9)) + 2) / 5) + $d - 1;
	$era * 146097 + $yoe * 365 + int($yoe / 4) - int($yoe / 100) + $doy - 719468;
}

sub _civil
{
	my ($z) = @_;
	$z += 719468;
	my $era = POSIX::floor($z / 146097);
	my $doe = $z - $era * 146097;
	my $yoe = int(($doe - int($doe / 1460) + int($doe / 36524) - int($doe / 146096)) / 365);
	my $doy = $doe - (365 * $yoe + int($yoe / 4) - int($yoe / 100));
	my $mp = int((5 * $doy + 2) / 153);
	my $d = $doy - int((153 * $mp + 2) / 5) + 1;
	my $m = $mp + ($mp < 10 ? 3 : -9);
	($yoe + $era * 400 + ($m <= 2 ? 1 : 0), $m, $d);
}

sub _offset
{
	my ($sign, $h, $m) = ($_[0] =~ /\A([-+])([0-9]{2})([0-9]{2})\z/);
	($sign eq '-' ? -60 : 60) * ($h * 60 + $m);
}

sub epoch
{
	my ($date, $time, $zone) = @_;
	my ($y, $mo, $d) = split /[-\/]/, $date;
	my ($h, $mi, $s, $frac) = split /[:.]/, $time;
	my $t = _days($y, $mo, $d) * 86400 + $h * 3600 + $mi * 60 + $s - _offset($zone);
	return $t unless defined $frac && $frac =~ /[1-9]/;
	return "$t.$frac" if $t >= 0;
	# The fraction counts up from $t, but the digits of a negative number
	# count down from zero.
	my $n = length $frac;
	sprintf '-%d.%0*d', -$t - 1, $n, 10 ** $n - $frac;
}

sub from_epoch
{
	my ($epoch, $zone) = @_;
	my ($sign, $t, $frac) = ($epoch =~ /\A(-?)([0-9]+)(?:\.([0-9]+))?\z/);
	$frac = undef if defined $frac && $frac !~ /[1-9]/;
	if ($sign) {
		$t = -$t;
		if (defined $frac) {
			my $n = length $frac;
			$t--;
			$frac = sprintf '%0*d', $n, 10 ** $n - $frac;
		}
	}
	$t += _offset($zone);
	my $days = POSIX::floor($t / 86400);
	my $s = $t - $days * 86400;
	my ($y, $mo, $d) = _civil($days);
	$y >= 0 && $y <= 9999
		or die diag("the year of Unix time %q should have four digits", $epoch) . "\n";
	(sprintf('%04d-%02d-%02d', $y, $mo, $d),
		sprintf('%02d:%02d:%02d', int($s / 3600), int($s / 60) % 60, $s % 60)
		. (defined $frac ? ".$frac" : ''));
}

# Not every strftime has %z.
sub local_zone
{
	my ($epoch) = @_;
	my @t = localtime $epoch;
	return '-0000' if POSIX::strftime('%Z', @t) =~ /\A(?:UTC|UCT)\z/;
	my $offset = _days($t[5] + 1900, $t[4] + 1, $t[3]) * 86400
		+ $t[2] * 3600 + $t[1] * 60 + $t[0] - $epoch;
	my $min = int(abs($offset) / 60);
	sprintf '%s%02d%02d', $offset < 0 ? '-' : '+', int($min / 60), $min % 60;
}

# Each checks a field and returns what to store.
my %CHECK = (
	version => sub {
		my ($s) = @_;
		$s =~ /\Av[!-~]+\z/
			or die diag("version %q should be `v' and printable ASCII without spaces", $s) . "\n";
		$s;
	},
	date => sub {
		my ($s) = @_;
		if ($s =~ /\A$DATE\z/) {
			my ($y, $m, $d) = split /[-\/]/, $s;
			return $s if $m >= 1 && $m <= 12 && $d >= 1
				&& join(' ', _civil(_days($y, $m, $d))) eq join(' ', map { 0 + $_ } $y, $m, $d);
		}
		die diag("date %q should be a valid YYYY-MM-DD or YYYY/MM/DD", $s) . "\n";
	},
	time => sub {
		my ($s) = @_;
		if ($s =~ /\A$TIME\z/) {
			my ($h, $m, $sec) = split /[:.]/, $s;
			return $s if $h <= 23 && $m <= 59 && $sec <= 60;
		}
		die diag("time %q should be a valid HH:MM:SS[.fffffffff]", $s) . "\n";
	},
	zone => sub {
		my ($s) = @_;
		if ($s =~ /\A$ZONE\z/) {
			return '-0000' if $s eq 'Z';
			(my $z = $s) =~ tr/://d;
			$z .= '00' if length $z == 3;
			return $z if substr($z, 3) <= 59;
		}
		die diag("time zone %q should be +HHMM or -HHMM", $s) . "\n";
	},
	epoch => sub {
		my ($s) = @_;
		$s =~ /\A-?[0-9]{1,12}(?:\.[0-9]{1,9})?\z/
			or die diag("Unix time %q should be a number of seconds", $s) . "\n";
		$s;
	},
);

my %DEFAULT = (
	name => '-', version => '',
	date => '1970-01-01', time => '00:00:00', zone => '-0000',
	text => '',
);

sub kind { $KIND{ $_[1] }; }

sub parse
{
	my ($class, $value) = @_;
	my $self = bless { %DEFAULT }, $class;
	my $rest = _strip($value);
	# The last field keeps its white space, so fields are cut off the front.
	my $next = sub {
		$rest =~ s/\A([^ \t]+)[ \t]*// ? $1 : undef;
	};
	my $name = $next->();
	defined $name or return $self;
	$self->{name} = $name;
	$self->{version} = $CHECK{version}->($next->()) if $rest =~ /\Av/;
	foreach my $field (qw( date time zone )) {
		my $s = $next->();
		defined $s or return $self;
		$self->{$field} = $CHECK{$field}->($s);
	}
	$self->{text} = $rest;
	$self;
}

sub format
{
	my ($self) = @_;
	join ' ', grep { length } map { $self->{$_} } qw( name version date time zone text );
}

sub get
{
	my ($self, $field, $slice) = @_;
	my $kind = $self->kind($field);
	defined $kind or die diag("unknown field %q", $field) . "\n";
	my $s = $field eq 'datetime' ? join(' ', @{$self}{qw( date time zone )})
		: $field eq 'unixtime' ? join(' ', epoch(@{$self}{qw( date time zone )}), $self->{zone})
		: $field eq 'user' ? take($self->{text}, 'words', 0)
		: $self->{$field};
	take($s, $kind, $slice);
}

sub assign
{
	my ($self, $field, $slice, $value) = @_;
	my $kind = $self->kind($field);
	defined $kind or die diag("unknown field %q", $field) . "\n";
	$value = _strip($value);
	($field, $kind, $slice) = ('text', 'words', 0) if $field eq 'user' && !defined $slice;
	defined $slice && $kind eq 'atom'
		and die diag("[%s] should follow a field with parts", $slice) . "\n";

	if ($field eq 'datetime' || $field eq 'unixtime') {
		$self->_assign_time($field, defined $slice ? $slice : '', $value);
	} elsif (defined $slice) {
		$self->{$field} = put($self->{$field}, $kind, $slice, $value);
	} elsif (length $value && $CHECK{$field}) {
		$self->{$field} = $CHECK{$field}->($value);
	} else {
		$self->{$field} = $value;
	}
	$self->{$field} = $DEFAULT{$field}
		if exists $DEFAULT{$field} && $self->{$field} eq '';
	$self;
}

sub _assign_time
{
	my ($self, $field, $slice, $value) = @_;
	my @slot = $field eq 'datetime' ? qw( date time zone ) : qw( epoch zone );
	my ($from, $n, $open) = _range($slice, scalar @slot);
	$n or die diag("%q should select a part of %s", "[$slice]", $field) . "\n";
	@slot = @slot[$from .. $from + $n - 1];

	# ISO 8601 glues the parts together.
	if ($field eq 'datetime') {
		$value =~ s/\A($DATE)T/$1 /;
		$value =~ s/($TIME)($ZONE)\z/$1 $2/;
	}
	my @new = split /[ \t]+/, $value;
	@new == @slot || ($open && @new && @new < @slot)
		or die diag("%q should have %s", $value,
			($open && @slot > 1 ? 'at least the first of: ' : '') . join(', ', @slot)) . "\n";

	my %new;
	foreach my $slot (@slot) {
		my $s = shift @new;
		$new{$slot} = defined $s ? $CHECK{$slot}->($s) : $DEFAULT{$slot};
	}
	if ($field eq 'unixtime') {
		my $epoch = defined $new{epoch} ? $new{epoch}
			: epoch(@{$self}{qw( date time zone )});
		my $zone = defined $new{zone} ? $new{zone} : $self->{zone};
		my ($date, $time) = from_epoch($epoch, $zone);
		%new = (date => $date, time => $time, zone => $zone);
	}
	@{$self}{keys %new} = values %new;
}

=head1 SEE ALSO

L<mkident(1)>, L<git-mkident(1)>, L<ident(1)>

=cut

1;
