#!perl
#
# t/ident.t - values, their fields, and escapes

use utf8;
use strict;
use warnings;
use Test::More tests => 104;

use RdKw::Rev::Ident qw(
	keywords find_keyword from_bytes to_bytes escape unescape_unicode
	take put epoch from_epoch);

my $CLASS = 'RdKw::Rev::Ident';
my $VALUE = 'a/b/c.pm v0.01_00 2026-12-29 08:35:28 -0600 me  and	you';

sub get { my ($field, $slice, $value) = @_; $CLASS->parse(defined $value ? $value : $VALUE)->get($field, $slice); }
sub set
{
	my ($field, $slice, $new, $value) = @_;
	my $id = eval { $CLASS->parse(defined $value ? $value : $VALUE)->assign($field, $slice, $new) };
	$id ? $id->format : "error: $@";
}

# --- finding keywords
{
	my $s = "\$Id\$ \$HOME:\$PATH \$Rev: 5 \$\$Empty: \$ \$No: x\$ \$Id: b \$\n\$Id: \n\$";
	is_deeply([ map { "$_->{key}=$_->{value}" } keywords($s) ], [ 'Rev=5', 'Empty=', 'Id=b' ],
		'keywords have white space around the value');
	is_deeply(find_keyword($s, 'Id'), { key => 'Id', value => '', start => 0, length => 4 },
		'find_keyword finds the unexpanded form');
	is(find_keyword($s, 'Nope'), undef, 'no such keyword');
	is(find_keyword('$Id:$', 'Id')->{length}, 5, 'an empty value with a colon');
}

# --- reading
foreach (
	[ name => undef, 'a/b/c.pm' ], [ name => -1, 'c.pm' ], [ name => '1:', 'b/c.pm' ],
	[ name => ':-1', 'a/b' ], [ version => undef, 'v0.01_00' ], [ date => undef, '2026-12-29' ],
	[ time => undef, '08:35:28' ], [ zone => undef, '-0600' ], [ text => undef, 'me  and	you' ],
	[ text => '', 'me and you' ], [ text => ':', 'me and you' ], [ text => 0, 'me' ],
	[ text => -1, 'you' ], [ text => '1:', 'and you' ], [ text => '1:-0', 'and you' ],
	[ text => '1:-1', 'and' ], [ text => '-0', '' ], [ text => 9, '' ], [ text => '2:1', '' ],
	[ text => '-9:1', 'me' ], [ user => undef, 'me' ],
	[ datetime => undef, '2026-12-29 08:35:28 -0600' ], [ datetime => '1:', '08:35:28 -0600' ],
	[ unixtime => undef, '1798554928 -0600' ], [ unixtime => 0, '1798554928' ],
) {
	my ($field, $slice, $want) = @$_;
	is(get($field, $slice), $want, "read .$field" . (defined $slice ? "[$slice]" : ''));
}
foreach (
	[ 'a//b/' => 'a/b' ], [ './a/./b' => 'a/b' ], [ 'a/../b' => 'b' ], [ 'a/..' => '.' ],
	[ '../../a' => '../../a' ], [ '/../a' => '/a' ], [ '///a' => '/a' ], [ '//a' => '//a' ],
	[ '-' => '-' ], [ '...' => '...' ],
) {
	my ($path, $want) = @$_;
	is(take($path, 'path', ''), $want, "`$path' is normalized");
}
is(put('a b c', 'words', '1:', 'x y z'), 'a x y z', 'put');
is(put('a/b', 'path', 1, 'c'), 'a/c', '... in a path');
is(take('./a//b', 'path', ':'), 'a/b', '... as with [:]');
is(take('a b c', 'words', '0,1'), "a\0b", 'a range includes the end');
is($CLASS->parse('x')->assign('name', '', './a//b')->format, 'a/b 1970-01-01 00:00:00 -0000', 'write .name[]');
is(get(datetime => undef, ''), '1970-01-01 00:00:00 -0000', 'the default time');
is(get(name => undef, ''), '-', 'the default name');
is($CLASS->parse('x 2020/01/02')->format, 'x 2020/01/02 00:00:00 -0000', 'missing fields are added');
foreach ('x 5.8 2020-01-01', 'x 2020-02-30', 'x 2020-01/01', 'x 2020-01-01 24:00:00', 'x 2020-01-01 00:00:00 me') {
	is(eval { $CLASS->parse($_); 1; }, undef, "`$_' is invalid");
}
like($@, qr/\Atime zone `me' should be/, 'the message says what should be there');

# --- writing
my $T = '2026-12-29 08:35:28 -0600';
my $X = "me  and\tyou";
foreach (
	[ name => undef, 'x', "x v0.01_00 $T $X" ],
	[ name => -1, 'x', "a/b/x v0.01_00 $T $X" ],
	[ name => ':-1', 'lib', "lib/c.pm v0.01_00 $T $X" ],
	[ name => undef, '', "- v0.01_00 $T $X" ],
	[ version => undef, '', "a/b/c.pm $T $X" ],
	[ date => undef, '2020/01/02', "a/b/c.pm v0.01_00 2020/01/02 08:35:28 -0600 $X" ],
	[ zone => undef, 'Z', "a/b/c.pm v0.01_00 2026-12-29 08:35:28 -0000 $X" ],
	[ zone => undef, '+05:30', "a/b/c.pm v0.01_00 2026-12-29 08:35:28 +0530 $X" ],
	[ text => undef, " a  b ", "a/b/c.pm v0.01_00 $T a  b" ],
	[ text => '', " a  b ", "a/b/c.pm v0.01_00 $T a b" ],
	[ text => '1:', 'x y z', "a/b/c.pm v0.01_00 $T me x y z" ],
	[ user => undef, 'claude', "a/b/c.pm v0.01_00 $T claude and you" ],
	[ datetime => undef, '2020-01-02', "a/b/c.pm v0.01_00 2020-01-02 00:00:00 -0000 $X" ],
	[ datetime => undef, '2020-01-02T03:04:05.5+01:00', "a/b/c.pm v0.01_00 2020-01-02 03:04:05.5 +0100 $X" ],
	[ datetime => ':', '2020-01-02T03:04:05Z', "a/b/c.pm v0.01_00 2020-01-02 03:04:05 -0000 $X" ],
	[ datetime => '0:2', '2020-01-02 03:04:05', "a/b/c.pm v0.01_00 2020-01-02 03:04:05 -0600 $X" ],
	[ datetime => 1, '03:04:05', "a/b/c.pm v0.01_00 2026-12-29 03:04:05 -0600 $X" ],
	[ unixtime => undef, '0', "a/b/c.pm v0.01_00 1970-01-01 00:00:00 -0000 $X" ],
	[ unixtime => 0, '0', "a/b/c.pm v0.01_00 1969-12-31 18:00:00 -0600 $X" ],
	[ unixtime => 1, 'Z', "a/b/c.pm v0.01_00 2026-12-29 14:35:28 -0000 $X" ],
) {
	my ($field, $slice, $new, $want) = @$_;
	is(set($field, $slice, $new), $want, "write .$field" . (defined $slice ? "[$slice]" : '') . " = `$new'");
}
is(set(user => undef, 'me', 'x'), 'x 1970-01-01 00:00:00 -0000 me', 'the first word of an empty text');
is(set(text => -1, 'me', 'x'), 'x 1970-01-01 00:00:00 -0000 me', '... is also the last');
foreach (
	[ version => undef, '1.0' ], [ date => undef, 'today' ], [ text => 9, 'x' ], [ text => 0, 'x y' ],
	[ name => 0, 'x/y' ], [ datetime => '0:3', '2020-01-02' ], [ datetime => '0:-0', '2020-01-02 03:04:05' ],
	[ datetime => undef, '' ], [ datetime => 3, 'x' ], [ date => 0, '2020-01-02' ], [ nope => undef, 'x' ],
	[ unixtime => undef, '999999999999' ],
) {
	my ($field, $slice, $new) = @$_;
	like(set($field, $slice, $new), qr/\Aerror: (?!.* at \S+ line )/,
		"invalid: .$field" . (defined $slice ? "[$slice]" : '') . " = `$new'");
}

# --- Unix time
foreach (
	[ '0', '1970-01-01 00:00:00' ], [ '-1', '1969-12-31 23:59:59' ], [ '-0.25', '1969-12-31 23:59:59.75' ],
	[ '951782400', '2000-02-29 00:00:00' ], [ '-62167219200', '0000-01-01 00:00:00' ],
	[ '253402300799.001', '9999-12-31 23:59:59.001' ],
) {
	my ($epoch, $want) = @$_;
	my @got = from_epoch($epoch, '-0000');
	is("@got", $want, "from $epoch");
	is(epoch(@got, '-0000'), $epoch, '... and back');
}

# --- escapes
is(escape("a b\t\$\x7f炒\x{a0}", 'path', 0), 'a\040b\011\044\177炒\302\240', 'escape a path');
is(escape("a b\t\$\x01炒", 'words', 1), "a b\t\\044\\001\\347\\202\\222", 'escape words in ASCII');
is(from_bytes("\xe7\x82\x92\xff"), '炒\377', 'a byte that is not UTF-8 is escaped');
is(to_bytes(from_bytes('a\\040\\x', 1)), 'a\\040\\x', 'a literal backslash comes back');
is(unescape_unicode('\347\202\222\040\101\377'), '炒\040\101\377', 'only UTF-8 is decoded');
