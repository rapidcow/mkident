#!perl
#
# t/mkident.t - the mkident script

use utf8;
use strict;
use warnings;
use Test::More tests => 171;

use Encode qw( encode );
use FindBin;
use lib "$FindBin::Bin/lib";
use E2E qw( enter capture slurp spew );
use TestPaths qw( script_path );

my $script = script_path('mkident');
enter();

sub mkident { my ($in, @args) = @_; capture($in, $^X, $script, map { encode('UTF-8', $_) } @args); }
sub is_run
{
	my ($args, $in, $want, $name) = @_;
	my ($out, $err, $status) = mkident($in, @$args);
	is($status, 0, "$name: status") or diag $err;
	is($out, encode('UTF-8', $want), $name);
}
sub fails
{
	my ($args, $in, $want, $status, $name) = @_;
	my ($out, $err, $got) = mkident($in, @$args);
	is($got, $status, "$name: status");
	like($err, $want, $name);
}

my $ID = 'lib/a.c v1 2026-12-29 08:35:28 -0600 me too';
my $TEXT = "/* \$Id: $ID \$ */\n\xff \$Rev: 5 \$\n";
spew('a.c', $TEXT);

# --- access mode
is_run([ 'a.c' ], '', "Id: $ID\nRev: 5\n", 'the default is -X ""');
is_run([ '-x', '', 'a.c' ], '', "$ID\n5\n", '-x ""');
is_run([ qw( -X -- a.c ) ], '', "Id: $ID\nRev: 5\n", '-X without a keyword');
is_run([ qw( -0x Id.name[-1] -XRev a.c ) ], '', "a.c\0Rev: 5\0", '-0');
is_run([ qw( -072 -x Id.version -x _ a.c - ) ], '$Id$', 'v1:a.c::-:', 'files, in order');
{
	spew('st', '$Id: a/./b $ ');
	utime 1000, 2000, 'st';
	is_run([ '-x', 'Id.name', '-x', '${_.size} ${_.atime} ${_.mtime}', 'st' ], '', "a/./b\n13 1000 -0000 2000 -0000\n", 'the status of a file');
	is_run([ qw( -x _.ctime st ) ], '', (stat 'st')[10] . " -0000\n", '_.ctime');
	{
		local $ENV{TZ} = 'XST-5:30XDT,M3.2.0,M11.1.0';
		utime 1000, 1720000000, 'st';
		is_run([ qw( -x _.atime -x _.mtime[1] st ) ], '', "1000 +0530\n+0630\n", 'local time zones');
		is_run([ qw( -x _.mtime.date -x _.mtime.time -x _.mtime.zone -x _.mtime.datetime[1:] -x _.mtime.unixtime[0] st ) ], '',
			"2024-07-03\n16:16:40\n+0630\n16:16:40 +0630\n1720000000\n", 'fields of a time');
		is_run([ qw( -Zi -x _.mtime.zone st ) ], '', "+0630\n", '-Zi keeps other zones');
		$ENV{TZ} = 'XST3:30';
		is_run([ qw( -x _.atime st ) ], '', "1000 -0330\n", '... to the west');
		$ENV{TZ} = 'GMT0';
		is_run([ qw( -x _.atime st ) ], '', "1000 +0000\n", '... and GMT is not UTC');
		is_run([ $_, qw( -x _.atime st ) ], '', "1000 -0000\n", "... except with $_") foreach qw( -Z -Zii );
		utime 1000, 2000, 'st';
	}
	is_run([ qw( -x _[] -x Id.name[] .///./st ) ], '', "st\na/b\n", 'normalized paths');
	is_run([ '-qtiId.unixtime:${_.mtime}', 'st' ], '', '', 'the date from _.mtime');
	is(join(' ', slurp('st'), (stat 'st')[9]), '$Id: a/./b 1970-01-01 00:33:20 -0000 $  2000', '... is what the file keeps');
	fails([ "-x$_", 'st' ], '', qr/unknown variable/, 1, $_) foreach qw( _.size.date _.mtime.year );
	is((mkident('', '-Za', 'st'))[2], 2, '-Za without git');
	fails([ qw( -x _.mode st ) ], '', qr/unknown variable/, 1, 'another part of the status');
}
is_run([ '-x', '${_}=${Id.version}', 'a.c' ], '', "a.c=v1\n", 'a template');
fails([ qw( -072 -x Id.time a.c ) ], '', qr/should not contain the separator \\072/, 1, 'a value with the separator');
fails([ qw( -x Nope a.c ) ], '', qr/`a\.c' should have the keyword \$Nope\$/, 1, 'a missing keyword');
fails([ qw( -x Id -i Rev:1 a.c ) ], '', qr/^usage:/m, 2, '-x and -i');
fails([ qw( -tx Id -o out a.c ) ], '', qr/-t should have -i or -I/, 2, '-t in access mode');
fails([ qw( -ti Id:x -o - a.c ) ], '', qr/-t should have an output file/, 2, '-t without an output file');
fails([ qw( -x Id.nope a.c ) ], '', qr/unknown field/, 2, 'an unknown field');

# --- modify mode
is_run([ qw( -qi Id.user:claude -i Rev:6 -i Id.zone:Z a.c ) ], '', '', 'modify in place');
(my $want = $TEXT) =~ s/-0600 me/-0000 claude/;
$want =~ s/Rev: 5/Rev: 6/;
is(slurp('a.c'), $want, '... and nothing else changes');
{
	spew('b.c', '$Id: x v1 $');
	my ($out) = mkident('', '-i', 'Id.version:v2', '-i', 'Id.text:${Id.version} ${$} $x ${_}', '-o', '-', 'b.c');
	is($out, '$Id: x v2 1970-01-01 00:00:00 -0000 v1 \\044 \\044x b.c $', 'interpolation sees the old values');
	($out) = mkident('', '-ei', 'Id.text:${Id} \\040', '-o', '-', 'b.c');
	is($out, '$Id: x v1 1970-01-01 00:00:00 -0000 \\044{Id} \\134040 $', '-e takes the value literally');
	is(slurp('b.c'), '$Id: x v1 $', '-o - leaves the file alone');
}
fails([ '-i', 'Id.text:${Id', 'b.c' ], '', qr/should end with a brace/, 1, 'an open brace');
fails([ '-i', '_:x', 'b.c' ], '', qr/variable is read-only/, 2, 'a variable is read-only');
is_run([ qw( -i Id.version -i Id.user ) ], "v3\nme\n\$Id: x \$\n",
	"\$Id: x v3 1970-01-01 00:00:00 -0000 me \$\n", 'the file follows the records');
is_run([ qw( -qI Id.version b.c ) ], "Id.version: v4\n", '', '-I');
like(slurp('b.c'), qr/x v4 /, '... removes the prefix');
fails([ qw( -I Id.version b.c ) ], "Rev: v5\n", qr/should start with/, 1, '-I with another prefix');
fails([ qw( -i Id.version -i Id.user b.c ) ], "v5\n", qr/should have a value for `Id\.user'/, 1, 'too few records');
{
	spew('c.c', '$Id: $ $Rev: $');
	my ($all) = mkident('', '-x', '', 'a.c');
	is_run([ '-qi', '', 'c.c' ], $all, '', 'copy all keywords');
	is((mkident('', '-x', '', 'c.c'))[0], $all, '... and get the same');
}
{
	my @f = map { "f$_" } 1 .. 2;
	spew($_, '$Id$') foreach @f;
	mkident("v7\n", qw( -i Id.version ), @f);
	is(slurp($f[1]), '$Id: - v7 1970-01-01 00:00:00 -0000 $', 'all files get the same value');
	spew('bad', 'nothing');
	fails([ qw( -i Id.version:v8 f1 bad ) ], '', qr/`bad' should have/, 1, 'one bad file');
	like(slurp('f1'), qr/ v7 /, '... and no file is modified');
	fails([ qw( -i Id:x -o out ), @f ], '', qr/^usage:/m, 2, '-o with two files to modify');
}

{
	spew('f3', '$Id: x $');
	is_run([ qw( -x Id.version f3 ) ], '', "\n", 'an empty value is a record');
	is_run([ qw( -qi Id.version f1 ) ], "\n", '', '... that can be read');
	like(slurp('f1'), qr/\$Id: - 1970/, '... and clears the field');
	fails([ qw( -l f1 ) ], '', qr/unknown option `-l'/, 2, 'there is no -l');
}

# --- dry run
# Like is_run, without the lines about times
sub is_dry
{
	my ($args, $in, $want, $name) = @_;
	my ($out, $err, $status) = mkident($in, @$args);
	is($status, 0, "$name: status") or diag $err;
	$out =~ s/^.*: _\.[am]time: .*\n//mg;
	is($out, $want, $name);
}
{
	spew('n1', '$Id: x v1 $');
	spew('n 2', '$Id: x v1 $');
	spew('n3', '$Id: x v2 1970-01-01 00:00:00 -0000 $');
	my $T0 = '1970-01-01 00:00:00 -0000';
	my @f = ('n1', 'n 2', 'n3');
	is_dry([ qw( -nI Id.version ), @f ], "Id.version: v2\n", "n1: Id: \"x v1\" -> \"x v2 $T0\"\n`n 2': Id: \"x v1\" -> \"x v2 $T0\"\n"
		. "Would write n1\nWould write `n 2'\n", '-n prints what would change');
	is(slurp('n1'), '$Id: x v1 $', '... and writes nothing');
	is_dry([ qw( -nI Id.version:v2 -o new n1 ) ], '', "n1: Id: \"x v1\" -> \"x v2 $T0\"\nWould write new\n", '-n and -o');
	is_dry([ qw( -ni Id:y n1 ) ], '', "n1: Id: \"x v1\" -> \"y\"\nWould write n1\n", '-n always quotes values');
	ok(!-e 'new', '... does not make the file') or diag slurp('new');
	utime 1000, 2000, 'n1';
	utime 3000, 4000, 'n3';
	like((mkident('', qw( -ni Id:y n1 )))[0],
		qr/^n1: _\.atime: \S+ -> [0-9.]{10,}\nn1: _\.mtime: 2000 -> [0-9.]{10,}\nWould/m, '-n prints the times');
	unlike((mkident('', qw( -nti Id:y n1 )))[0], qr/time:/, '... which -t keeps');
	like((mkident('', qw( -nti Id:y -o n3 n1 )))[0], qr/^n3: _\.mtime: 4000 -> 2000\n/m, '... or copies to another file');
	like((mkident('', qw( -nti Id:y -o new n1 )))[0], qr/^new: _\.mtime: "" -> 2000\n/m, '... even a new one');
	is((stat 'n1')[9], 2000, '... and does not touch');
	fails([ qw( -ni Id.date:x n1 ) ], '', qr/should be a valid/, 1, '-n still checks values');
	is(join('|', mkident('', qw( -nx Id n1 ))), "x v1\n|Nothing to modify.\n|0", '-n in access mode');
	is(join('|', mkident('', qw( -nqx Id n1 ))), "x v1\n||0", '... and -q');
	is_run([ qw( -nx Id -o new n1 ) ], '', "Would write new\n", '... and -o');
	ok(!-e 'new', '... which writes nothing') or diag slurp('new');
	is_run([ qw( -ni Id.version:v2 n3 ) ], '', "Nothing to modify.\n", '-n when nothing would change');
	is_run([ qw( -nqi Id:y n1 ) ], '', '', '-nq');
	is_run([ qw( -i Id.version:v2 n3 ) ], '', '', 'nothing changes');
	is_dry([ qw( -ti Id:y n1 ) ], '', "n1: Id: \"x v1\" -> \"y\"\nWrote n1\n", 'the report without -n');
	utime 1000, 2000, 'n1';
	my ($out) = mkident('', qw( -i Id:z n1 ));
	like($out, qr/^n1: _\.mtime: 2000 -> ([0-9]+)/m, '... prints the times');
	is($out =~ /^n1: _\.mtime: 2000 -> ([0-9]+)/m && $1, (stat 'n1')[9], '... that the file has');
	is_run([ qw( -x Id -o new n1 ) ], '', "Wrote new\n", 'the report in access mode');
	is_run([ qw( -i Id:q -o - n1 ) ], '', '$Id: q $', 'no report if the output is the file');
	mkdir 'd' or die;
	SKIP: {
		eval { symlink '../n1', 'd/l1'; } && symlink 'd/l1', 'l2' or skip 'no symbolic links', 2;
		is_dry([ qw( -ni Id:w l2 ) ], '', "l2: Id: \"z\" -> \"w\"\nWould write l2 -> d/../n1\n", '-n and symbolic links');
		is_dry([ qw( -i Id:w l2 ) ], '', "l2: Id: \"z\" -> \"w\"\nWrote l2 -> d/../n1\n", '... and without -n');
	}
	spew('p1', '$Id$');
	(undef, undef, my $status) = mkident('$Id$', qw( -qi Id:both p1 - ));
	is("$status " . slurp('p1'), '0 $Id: both $', 'the standard input is not the only file');
	is((mkident('', qw( -ni Id:x )))[2], 2, '-n without an output file');
	is((mkident('', qw( -ni Id:x -o - n1 )))[2], 2, '-n with -o -');
}

# --- -v and -E
is_run([ qw( -x Id.unixtime -v ), 'Id=- 2020-02-02 02:02:02 -0000', '/dev/null' ], '', "1580608922 -0000\n", '-v and /dev/null');
is_run([ '-x', 'Id', '-xx1', '-x', 'x1[1]', '-v', 'Id=  $a\\101=  b', '-vx1=', 'a.c' ], '', "  \\044a\\134101=  b\n\n\n", '-v takes the value literally');
is_run([ '-ex', 'Id', '-v', "Id=\t\$a\\101 ", 'a.c' ], '', "\t\$a\\101 \n", '... and -e prints it');
is_run([ qw( -v _=x -x _ -x _.name a.c ) ], '', "x\nx\n", '-v shadows a variable');
fails([ qw( -v _=x -x _.mtime a.c ) ], '', qr/unknown field/, 1, '... with all fields') ;
is_run([ qw( -v v=x -X v -X ${v}-${Rev} a.c ) ], '', "v: x\n\${v}-\${Rev}: x-6\n", '... in a template');
{
	local $ENV{FOO_1} = 'a b';
	is_run([ qw( -E FOO_1 -x env_FOO_1[1] /dev/null ) ], '', "b\n", '-E');
	spew('e1', '$Id$');
	is_run([ qw( -q -EFOO_1 -v ), 'Id=  c  ', '-i', 'Id.name:${env_FOO_1}', '-i', 'Id.text:${Id}', 'e1' ], '', '', 'variables in a value');
	is(slurp('e1'), '$Id: a\040b 1970-01-01 00:00:00 -0000 c $', '... are normalized as usual');
	delete $ENV{FOO_1};
	fails([ qw( -E FOO_1 a.c ) ], '', qr/should have the variable `FOO_1'/, 1, '-E without the variable');
}
fails([ "-v$_", 'a.c' ], '', qr/should be a name, `=', and a value/, 2, "-v $_") foreach qw( x x.y=z =z );
fails([ qw( -x nope_x a.c ) ], '', qr/unknown variable `nope_x'/, 1, 'an unknown variable');
fails([ qw( -v x_=1 -i x_:2 a.c ) ], '', qr/read-only/, 2, 'an assignment to -v');
is_run([ '-x', '', '/dev/null' ], '', '', '/dev/null is empty');

# --- encoding
is_run([ qw( -C1 -qi ), 'Id.name:炒 飯', 'b.c' ], '', '', 'a Unicode name');
is_run([ qw( -C1 -x Id.name b.c ) ], '', "炒\\040飯\n", '... is printed as it is');
is_run([ qw( -x Id.name b.c ) ], '', "\\347\\202\\222\\040\\351\\243\\257\n", '... or escaped in ASCII');
is_run([ qw( -ex Id.name b.c ) ], '', "炒 飯\n", '... or decoded with -e');
is((mkident('', qw( -C stdout:latin1 -x Rev a.c )))[1],
	"mkident: W: stdout is always UTF-8 or ASCII; ignoring iso-8859-1\n", 'stdout in Latin-1');
{
	my ($bytes) = ("x \xff\\101");
	mkident($bytes, qw( -ei Id.name b.c ));
	is((mkident('', qw( -ex Id.name b.c )))[0], "$bytes\n", 'any bytes come back with -e');
}
