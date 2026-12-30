#!perl
#
# t/output.t - how output files are replaced

use strict;
use warnings;
use Test::More;

use FindBin;
use lib "$FindBin::Bin/lib";
use E2E qw( enter capture slurp spew );
use TestPaths qw( script_path );

BEGIN {
	plan skip_all => 'needs Unix files' if $^O eq 'MSWin32';
	plan tests => 34;
}

use RdKw::Rev::Ident::Output;
use Time::HiRes ();

my $script = script_path('mkident');
my $dir = enter();
sub mkident { capture('', $^X, $script, @_); }
sub mode { sprintf '%04o', (stat $_[0])[2] & 07777; }
sub names { opendir my $d, '.' or die; my @n = sort grep { !/\A\.\.?\z/ } readdir $d; "@n"; }
umask 022;

# --- attributes
spew('a', '$Id$');
chmod 0750, 'a';
utime 1000, 2000, 'a';
is((mkident(qw( -i Id.version:v1 a )))[2], 0, 'modify in place');
is(mode('a'), '0750', '... keeps the mode');
isnt((stat 'a')[9], 2000, '... but not the mtime');
utime 1000, 2000, 'a';
mkident(qw( -ti Id.version:v2 a ));
like(slurp('a'), qr/ v2 /, '-t modifies the file');
is((stat 'a')[9], 2000, '... and keeps the mtime');
my $inode = (stat 'a')[1];
mkident(qw( -i Id.version:v2 a ));
is((stat 'a')[1], $inode, 'a file that would not change is left alone');

SKIP: {
	eval { Time::HiRes::utime(1000.5, 2000.25, 'a'); } or skip 'no Time::HiRes::utime', 2;
	mkident(qw( -ti Id.version:v2 -o b a ));
	is((Time::HiRes::stat('b'))[9], 2000.25, '-t copies fractions of a second');
	unlink 'b';
	{
		# Without a cp that works, we set the times.
		mkdir 'bin';
		spew('bin/cp', "#!/bin/sh\nexit 1\n");
		chmod 0755, 'bin/cp';
		local $ENV{PATH} = 'bin';
		mkident(qw( -ti Id.version:v2 -o b a ));
		is((Time::HiRes::stat('b'))[9], 2000.25, '... also without cp');
		unlink 'b', 'bin/cp';
		rmdir 'bin';
	}
	utime 1000, 2000, 'a';
}
mkident(qw( -ti Id.version:v3 -o b a ));
is(mode('b'), '0750', '-o copies the mode of the input');
is((stat 'b')[9], 2000, '... and with -t, the mtime');
chmod 0600, 'b';
mkident(qw( -i Id.version:v4 -o b a ));
is(mode('b'), '0600', '... but keeps that of a file that exists');
mkident(qw( -x Id.version -o c a ));
is(slurp('c'), "v2\n", '-o in access mode');
is(mode('c'), '0644', '... makes a normal file');
is(names(), 'a b c', 'no temporary file is left');

SKIP: {
	my (undef, undef, $status) = capture('', qw( setfattr -n user.mkident -v yes a ));
	skip 'no extended attributes here', 1 unless $status eq '0';
	mkident(qw( -i Id.version:v5 a ));
	like((capture('', qw( getfattr -d a )))[0], qr/user\.mkident="yes"/, 'extended attributes are copied');
}

# --- links and special files
mkdir 'd';
spew('d/real', '$Id$');
symlink 'real', 'd/link' or die;
symlink 'd/link', 'link' or die;
mkident(qw( -i Id.version:v1 link ));
ok(-l 'link' && -l 'd/link', 'symbolic links stay') or diag names();
like(slurp('d/real'), qr/ v1 /, '... and the file at the end is replaced');
symlink 'new', 'd/dangling' or die;
mkident(qw( -x Id.version -o d/dangling a ));
is(slurp('d/new'), (mkident(qw( -x Id.version a )))[0], 'a dangling link makes its target');
symlink 'loop', 'loop' or die;
{
	my (undef, $err, $status) = mkident(qw( -x Id -o loop a ));
	is($status, 1, 'a loop of links is an error');
	like($err, qr/cannot follow `loop'/, '... with a message');
}
SKIP: {
	skip 'no /dev/null', 2 unless -c '/dev/null';
	is((mkident(qw( -x Id -o /dev/null a )))[2], 0, 'a device is written');
	ok(-c '/dev/null', '... and not replaced') or diag mode('/dev/null');
}
{
	my (undef, $err, $status) = mkident(qw( -x Id -o d a ));
	is($status, 1, 'a directory is an error');
	like($err, qr/`d': it should be a file/, '... with a message');
}
SKIP: {
	skip 'root can write everything', 3 if $> == 0;
	spew('ro', '$Id$');
	chmod 0444, 'ro';
	my (undef, $err, $status) = mkident(qw( -i Id.version:v1 ro ));
	is($status, 1, 'a file that is not writable is an error');
	like($err, qr/cannot write `ro'/, '... with a message');
	is(slurp('ro'), '$Id$', '... and is not replaced');
}

# --- temporary files
foreach my $sig (qw( HUP INT TERM )) {
	pipe my $r, my $w or die;
	my $pid = fork;
	defined $pid or die;
	unless ($pid) {
		exec $^X, '-MRdKw::Rev::Ident::Output', '-e', <<'EOF', fileno($w) or die;
$| = 1;
RdKw::Rev::Ident::Output->stage(".hidden", "x", name => "x");
print join(" ", glob("*.tmp")), "\n";
close STDOUT;
sleep 30;
EOF
	}
	close $w;
	my $tmp;
	for (1 .. 100) {
		($tmp) = glob '_hidden.*.tmp' and last;
		select undef, undef, undef, 0.05;
	}
	# The file appears before the handler does its work.
	select undef, undef, undef, 0.3;
	kill $sig => $pid;
	waitpid $pid, 0;
	is(defined $tmp ? $? & 127 : 'no file', { HUP => 1, INT => 2, TERM => 15 }->{$sig}, "SIG$sig ends the program");
	is(join(' ', glob '*.tmp'), '', '... without its temporary file, which is not hidden');
}
{
	capture('', $^X, '-MRdKw::Rev::Ident::Output', '-e',
		'RdKw::Rev::Ident::Output->stage("x", "x", name => "x"); die');
	is(join(' ', glob '*.tmp'), '', 'die removes the temporary file');
}
