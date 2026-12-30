#!perl
#
# t/git-mkident.t - the git-mkident script

use strict;
use warnings;
use Test::More;

use File::Spec;
use FindBin;
use lib "$FindBin::Bin/lib";
use E2E qw( enter capture slurp spew );
use TestPaths qw( script_path );

my $script = script_path('git-mkident');
my $dir = enter();
{
	my ($out) = capture('', qw( git version ));
	$out =~ /\Agit version ([0-9]+)\.([0-9]+)/ && ($1 > 2 || $1 == 2 && $2 >= 13)
		or plan skip_all => 'git 2.13 or later is not installed';
	plan tests => 137;
}

$ENV{HOME} = $dir;
$ENV{XDG_CONFIG_HOME} = $dir;
$ENV{GIT_CONFIG_NOSYSTEM} = 1;

sub git
{
	my ($out, $err, $status) = capture('', 'git', @_);
	$status eq '0' or die "git @_: $err";
	chomp $out;
	$out;
}
sub mkident { capture('', $^X, $script, @_); }
sub value
{
	my ($name, @args) = @_;
	my ($out, $err, $status) = mkident('-V', "\${$name}", @args);
	chomp $out;
	$status eq '0' ? $out : "error: $err";
}
sub ok_run
{
	my ($name, @args) = @_;
	my ($out, $err, $status) = mkident(@args);
	is($status, 0, $name) or diag $err;
	$out;
}
# Times are different in every run.
sub dry_run
{
	my $out = ok_run(@_);
	$out =~ s/^.*: _\.[am]time: .*\n//mg;
	$out =~ s/^HEAD: committer: .*\n//mg;
	$out;
}
sub commit
{
	my ($author, $committer, $mesg) = @_;
	local @ENV{qw( GIT_AUTHOR_DATE GIT_COMMITTER_DATE )} = ($author, $committer);
	git(qw( commit -q --allow-empty -m ), $mesg);
	git(qw( rev-parse HEAD ));
}
sub header
{
	my ($name) = @_;
	my ($s) = (git(qw( cat-file commit HEAD )) =~ /^$name (.*)$/m);
	$s;
}
sub id { (slurp($_[0]) =~ /\$Id: (.*) \$/) ? $1 : undef; }
sub blob_id { (git('show', $_[0]) =~ /\$Id: (.*) \$/) ? $1 : undef; }
sub status { git(qw( status --porcelain )); }

mkdir 'top' or die;
chdir 'top' or die;
git(qw( init -q ));
git(qw( config user.name ), 'A U Thor');
git(qw( config user.email author@example.com ));
spew('.mailmap', "Mapped <new\@example.org> <author\@example.com>\n");
mkdir 'sub dir' or die;
spew('sub dir/f', "\$Id\$\n1\n2\n3\n4\n5\n6\n7\n");
spew('other', "x\n");
git(qw( add . ));
my $first = commit('1000000000 -0600', '1000000100 +0100', 'first');
git('mv', 'sub dir/f', 'sub dir/g');
my $second = commit('1000001000 +0000', '1000001000 +0000', 'rename');

# --- variables
my $f = 'sub dir/g';
is(value('git_name', $f), 'sub\040dir/g', 'git_name is escaped');
is(value('git_name[-1]', $f), 'g', 'git_name[-1]');
is(value('git_HEAD', $f), $first, 'git_HEAD skips a pure rename');
is(value('git_HEAD[:12]', $f), substr($first, 0, 12), 'git_HEAD[:12]');
foreach (
	[ 'a', 'A U Thor <author@example.com> 1000000000 -0600' ],
	[ 'c', 'A U Thor <author@example.com> 1000000100 +0100' ],
	[ 'a[-2:]', '1000000000 -0600' ], [ 'a.t', '1000000000 -0600' ], [ 'a.t[0]', '1000000000' ],
	[ 'a.t[1]', '-0600' ], [ 'a.unixtime', '1000000000 -0600' ],
	[ 'a.i', '2001-09-08 19:46:40 -0600' ], [ 'a.date', '2001-09-08' ], [ 'a.time', '19:46:40' ], [ 'a.zone', '-0600' ],
	[ 'a.datetime', '2001-09-08 19:46:40 -0600' ], [ 'c.i', '2001-09-09 02:48:20 +0100' ],
	[ 'a.l', 'author' ], [ 'a.L', 'new' ], [ 'a.user', 'author' ], [ 'a.User', 'new' ],
	[ 'a.n', 'A U Thor' ], [ 'a.Name', 'Mapped' ], [ 'a.e', 'author@example.com' ], [ 'a.Mail', 'new@example.org' ],
) {
	my ($field, $want) = @$_;
	is(value("git_HEAD.$field", $f), $want, "git_HEAD.$field");
}
is(value('_', $f), 'sub\040dir/g', '_ is as in mkident');
is(value('git_HEAD.author.date', $f), '2001-09-08', 'author is a');
is(value('git_HEAD.committer', $f), 'A U Thor <author@example.com> 1000000100 +0100', 'committer is c');
{
	local $ENV{GIT_AUTHOR_DATE} = '1200000000 +0530';
	is(value('git_ident.a', $f), 'A U Thor <author@example.com> 1200000000 +0530', 'git_ident.a');
	is(value('git_ident.author.datetime'), '2008-01-11 02:50:00 +0530', '... has fields, and needs no file');
	is(value('git_ident.a.N'), 'Mapped', '... and the .mailmap');
	like(value('git_ident.c.t'), qr/\A[0-9]{10} -0000\z/, 'git_ident.c is in UTC');
	like(value('git_ident'), qr/unknown variable/, 'git_ident alone');
}
chdir 'sub dir' or die;
is(value('git_name', 'g'), 'sub\040dir/g', 'git_name from a subdirectory');
is(value('git_HEAD', 'g'), $first, 'git_HEAD from a subdirectory');
chdir '..' or die;
like(value('git_name', '-'), qr/should have a name/, 'the standard input has no git_name');
like(value('git_HEAD.a.nope', $f), qr/unknown variable/, 'an unknown field');
spew('untracked', '$Id$');
is(value('git_name', 'untracked'), 'untracked', 'git_name of an untracked file');
like(value('git_HEAD', 'untracked'), qr/should be in a commit/, '... which has no git_HEAD');
unlink 'untracked';

# --- the work tree and the index
my @SET = ('-i', 'Id.datetime:${git_HEAD.a.datetime}', '-i', 'Id.name:${git_name}');
ok_run('modify the work tree', @SET, $f);
my $WANT = 'sub\040dir/g 2001-09-08 19:46:40 -0600';
my $CHANGE = "`$f': Id: \"\" -> \"sub\\\\040dir/g 2001-09-08 19:46:40 -0600\"";
is(id($f), $WANT, '... has the new value');
like(status(), qr/\A M /, '... and nothing is staged');
git('checkout', '--', $f);

spew($f, slurp($f) . "unstaged\n");
is(dry_run('-an', '-an', @SET, $f), "$CHANGE\nWould write `$f'\nWould write :`$f'\n", '-n says what -a Would write');
is(id($f), undef, '... and writes nothing');
{
	my $text = slurp($f);
	spew($f, "\$Id: old \$\n");
	is(dry_run('-an', '-an', '-i', 'Id:new', $f),
		"`$f': Id: \"old\" -> \"new\"\n:`$f': Id: \"\" -> \"new\"\nWould write `$f'\nWould write :`$f'\n",
		'... and what differs between the places');
	spew($f, $text);
}
spew('other', "staged\n");
git(qw( add other ));
ok_run('-a', '-a', @SET, $f);
is(git('show', ':other'), 'staged', '... keeps what else is staged');
is(id($f), $WANT, '-a modifies the work tree');
is(blob_id(":$f"), $WANT, '... and the index');
unlike(git('show', ":$f"), qr/unstaged/, '... but does not stage other changes');
is(git(qw( rev-parse HEAD )), $second, '... or touch HEAD');
git(qw( reset -q --hard ));

# --- HEAD
{
	local $ENV{GIT_COMMITTER_DATE} = '1100000000 +0200';
	is(dry_run('-wn', '-wn', @SET, $f), "$CHANGE\nWould write `$f'\nWould write :`$f'\nWould write HEAD:`$f'\nWould write HEAD\n",
		'-n says what -w Would write');
	like(ok_run('-w', '-w', @SET, $f),
		qr/^Wrote `sub dir\/g'\nWrote :`sub dir\/g'\nWrote HEAD:`sub dir\/g'\nWrote HEAD\n\[\S+ [0-9a-f]+\] rename\n sub dir\/g +\| +2 \+-\n 1 file changed, 1 insertion\(\+\), 1 deletion\(-\)\n\z/m,
		'... prints the commit and a diffstat');
}
is(status(), '', '-w leaves nothing to commit');
is(blob_id("HEAD:$f"), $WANT, '... and HEAD has the value');
is(git(qw( rev-parse HEAD~1 )), $first, '... and the same parent');
is(git(qw( log -1 --format=%s )), 'rename', '... and message');
like(header('committer'), qr/ 1100000000 \+0200\z/, '... and a new committer time');
like(header('author'), qr/ 1000001000 \+0000\z/, '... but the author time is kept');
is(git(qw( rev-parse HEAD@{1} )), $second, '... and the old commit is in the reflog');
{
	my $head = git(qw( rev-parse HEAD ));
	ok_run('-w again', '-w', @SET[2, 3], $f);
	is(git(qw( log -g -1 --format=%gs )), 'mkident: stamp 1 file: "sub dir/g"', '... has a reflog message');
	is(git(qw( rev-parse HEAD )), $head, '... does nothing if nothing changes');
}

# --- time zones, for a file that HEAD modifies
{
	local $ENV{GIT_COMMITTER_DATE} = '1100000000 +0200';
	ok_run('-wpZac', '-wpZac', '-i', 'Id.datetime:${git_HEAD.a.datetime}', $f);
	like(header('author'), qr/ 1000001000 -0000\z/, '... turns +0000 into -0000');
	like(header('committer'), qr/ 1100000000 \+0200\z/, '... and keeps other zones');
	is(id($f), 'sub\040dir/g 2001-09-09 02:03:20 +0000', '... but git_HEAD is what HEAD had');
	is(value('git_HEAD.a.zone', $f), '-0000', '... until it is written');
	ok_run('-wZc', '-wZc', '-i', 'Id.datetime:${git_HEAD.c.datetime}', $f);
	like(header('committer'), qr/ 1100000000 \+0200\z/, '... also without -p');
	is(blob_id("HEAD:$f"), 'sub\040dir/g 2004-11-09 13:33:20 +0200', '... but not in the file');
}
ok_run('-w in UTC', '-w', '-i', 'Id.user:x', $f);
like(header('committer'), qr/ -0000\z/, '... writes -0000');
{
	local $ENV{TZ} = 'GMT0';
	mkident('-w', '-i', 'Id.user:y', $f);
	like(header('committer'), qr/ \+0000\z/, '... but +0000 for GMT');
	is(value('git_ident.a.zone'), '+0000', '... also in git_ident');
	is((mkident(qw( -Z -V ${git_ident.a.zone} )))[0], "-0000\n", '... except with -Z');
	{
		local $ENV{GIT_COMMITTER_DATE} = '1100000000 +0000';
		is((mkident(qw( -Zi -V ${git_ident.c.t} )))[0], "1100000000 -0000\n", '... or -Zi');
	}
	my $head = git(qw( rev-parse HEAD ));
	is((mkident('-wZ'))[2], 0, '-wZ');
	is(git(qw( rev-parse HEAD )), $head, '... does not rewrite HEAD');
	mkident('-wZ', '-i', 'Id.user:x', $f);
	like(header('committer'), qr/ -0000\z/, '... but affects a new committer');
}

# --- the reflog
{
	my $reflog = sub { git(qw( log -g -1 --format=%gs )); };
	my $old = git(qw( rev-parse HEAD ));
	local $ENV{GIT_COMMITTER_DATE} = '1100000000 +0000';
	foreach (
		[ '+0000', '+0000', '-wpZac', 'author and committer time zones' ],
		[ '+0000', '+0000', '-wpZa', 'author time zone' ],
		[ '+0100', '+0000', '-wpZcaa', 'committer time zone' ],
		[ '-0000', '+0000', '-wZc', 'committer time zone' ],
	) {
		my ($author, $committer, $flag, $want) = @$_;
		(my $raw = git(qw( cat-file commit HEAD ))) =~ s/^(author .*) \S+$/$1 $author/m;
		$raw =~ s/^(committer .*) \S+$/$1 $committer/m;
		my ($oid) = capture("$raw\n", qw( git hash-object -t commit -w --stdin ));
		chomp $oid;
		git(qw( update-ref HEAD ), $oid);
		mkident($flag);
		is($reflog->(), "mkident: change $want", "$flag of $author and $committer");
	}
	my @file = map { "$_.c" } qw( a b c d );
	spew($_, '$Id$') foreach @file;
	git('add', @file);
	git(qw( commit -q -m files ));
	foreach (
		[ 2, '2 files: "a.c" and "b.c"' ], [ 3, '3 files: "a.c", "b.c", "c.c"' ],
		[ 4, '4 files: "a.c", "b.c", "c.c", etc.' ],
	) {
		my ($n, $want) = @$_;
		mkident('-w', '-i', "Id:$n", @file[0 .. $n - 1]);
		is($reflog->(), "mkident: stamp $want", "the reflog of $n files");
	}
	git(qw( reset -q --hard ), $old);
}

# --- assignments to git_HEAD
{
	my $old = git(qw( rev-parse HEAD ));
	local $ENV{GIT_COMMITTER_DATE} = '1300000000 +0200';
	my $ME = 'A U Thor <author@example.com>';
	my ($A, $C) = ("$ME 1000000000 -0600", "$ME 1000000100 +0100");
	my $set = sub {
		my @args = @_;
		mkident('-w', '-i', "git_HEAD.a:$A", '-i', "git_HEAD.c:$C");
		my (undef, $err, $status) = mkident(@args);
		$status eq '0' ? join("\n", header('author'), header('committer'),
			git(qw( log -g -1 --format=%gs ))) : $err;
	};
	foreach (
		[ [ 'git_HEAD.author.name:X Y' ], 'X Y <author@example.com> 1000000000 -0600', "$ME 1300000000 +0200",
			'author name and committer time zone' ],
		[ [ 'git_HEAD.c.time:00:00:00' ], $A, "$ME 999990000 +0100", 'committer time' ],
		[ [ 'git_HEAD.c.unixtime[1]:+0530' ], $A, "$ME 1000000100 +0530", 'committer time zone' ],
		[ [ 'git_HEAD.c:${git_ident.c}' ], $A, "$ME 1300000000 +0200", 'committer time and time zone' ],
		[ [ 'git_HEAD.a.user:me', 'git_HEAD.a.n[-1]:Z', 'git_HEAD.c.t:${git_HEAD.a.t}' ],
			'A U Z <me@example.com> 1000000000 -0600', "$ME 1000000000 -0600",
			'author name and email and committer time and time zone' ],
		[ [ 'git_HEAD.a.t:5 +0000', 'git_HEAD.c.t:5 +0000' ], "$ME 5 +0000", "$ME 5 +0000",
			'author and committer times and time zones' ],
	) {
		my ($refs, @want) = @$_;
		$want[2] = "mkident: change $want[2]";
		is($set->('-w', map { ('-i', $_) } @$refs), join("\n", @want), "@$refs");
	}
	like($set->(qw( -wZa -i git_HEAD.a.zone:+0000 )), qr/ -0000\n/, '-Z applies after an assignment');
	like($set->(qw( -wp -i git_HEAD.a.n:X -i git_HEAD.c.n:X )), qr/\A\Q$A\E\n\Q$C\E\n/, '-p undoes assignments');
	is(git(qw( rev-parse HEAD^{tree} )), git('rev-parse', "$old^{tree}"), '... and the files are the same');

	foreach (
		[ 'git_HEAD.a.n:x<y', qr/should not contain/ ], [ 'git_HEAD.a:x', qr/should be a name/ ],
		[ 'git_HEAD.a.t:1.5 +0000', qr/whole number/ ], [ 'git_HEAD.a.t:-5 +0000', qr/not negative/ ],
		[ 'git_HEAD.a.n:a\\012b', qr/should not contain/ ],
		[ 'git_HEAD.a.date:${Id.date}', qr/should have a file/ ], [ 'git_HEAD.a.date:${_.mtime.date}', qr/should have a file/ ],
	) {
		like($set->('-w', '-i', $_->[0]), $_->[1], "invalid: $_->[0]");
	}
	like($set->('-w', '-i', 'git_HEAD.a.n:${_}', $f, 'other'), qr/same for all files/, 'files that disagree');
	like($set->('-w', '-i', 'git_HEAD.a.n:${git_name[-1]}', $f), qr/\Ag </, 'a value from a file');
	foreach ([ qw( -i git_HEAD.a.n:x ) ], [ qw( -wi git_HEAD:x ) ], [ qw( -wi git_HEAD.a.N:x ) ], [ qw( -wi git_ident.a:x ) ]) {
		is((mkident(@$_))[2], 2, "usage: @$_");
	}
	$set->('-w', '-i', 'Id.user:q', '-i', 'git_HEAD.a.n:Q', $f);
	is(join(' ', header('author'), id($f) =~ /(\S+)\z/), 'Q <author@example.com> 1000000000 -0600 q', 'a keyword and git_HEAD');
	is((mkident('-wn', '-i', 'git_HEAD.a.n:R', '-i', 'git_HEAD.c:${git_HEAD.c}'))[0], 'HEAD: author: "Q <author\@example.com> 1000000000 -0600"'
		. ' -> "R <author\@example.com> 1000000000 -0600"' . "\nWould write HEAD\n", '-n prints the author');
	git(qw( reset -q --hard ), $old);
}

is((capture("a v1\nb v2\n", $^X, $script, qw( -i -an -Zii ), $f))[2], 1, 'two values for one keyword');
is((capture("a v1\n", $^X, $script, qw( -wi -Zaac ), $f))[2], 0, 'an empty -i, and repeated letters');
is(id($f), 'a v1', '... modify the file');

# --- the report
{
	my $branch = git(qw( symbolic-ref --short HEAD ));
	like(ok_run('-w on a branch', '-w', '-i', 'Id.user:b', $f), qr/^\[\Q$branch\E [0-9a-f]/m, '... prints its name');
	git(qw( update-ref refs/notes/commits HEAD ));
	git(qw( symbolic-ref HEAD refs/notes/commits ));
	like((mkident('-w', '-i', 'Id.user:c', $f))[0], qr/^\[refs\/notes\/commits [0-9a-f]/m, 'another ref has its full name');
	git(qw( checkout -q --detach ));
	like((mkident('-w', '-i', 'Id.user:d', $f))[0], qr/^\[detached HEAD [0-9a-f]/m, 'a detached HEAD');
	git('symbolic-ref', 'HEAD', "refs/heads/$branch");
	git(qw( reset -q --hard ));
	is((mkident('-aq', '-i', 'Id.user:e', $f))[0], '', '-aq prints nothing');
	is((mkident('-wq', '-i', 'Id.user:e', $f))[0], '', '... and neither does -wq');
	is((mkident('-wn'))[0], "", '-wn alone');
	is((mkident(qw( -vgit_HEAD=x -V ${git_HEAD} ), $f))[0], "x\n", '-v shadows git_HEAD');
	is((mkident('-wq', '-v', 'who=X Y', '-i', 'git_HEAD.a.n:${who}'))[2], 0, '-v and git_HEAD');
	like(header('author'), qr/\AX Y </, '... needs no file');
	git(qw( reset -q --hard ));
}

# --- signatures
{
	my $raw = git(qw( cat-file commit HEAD )) . "\n";
	$raw =~ s/^(committer .*\n)/$1gpgsig -----BEGIN PGP SIGNATURE-----\n \n abc\n -----END PGP SIGNATURE-----\n/m;
	my ($oid) = capture($raw, qw( git hash-object -t commit -w --stdin ));
	chomp $oid;
	git(qw( update-ref HEAD ), $oid);
	mkident('-w', '-i', 'Id.user:z', $f);
	unlike(git(qw( cat-file commit HEAD )), qr/gpgsig|PGP|abc/, 'a signature is removed');
}

# --- errors
{
	my $head = git(qw( rev-parse HEAD ));
	spew('other', '$Id$');
	my (undef, $err, $status) = mkident('-w', '-i', 'Id.user:no', $f, 'other');
	like($err, qr/`other' should have the keyword/, 'a file without the keyword in HEAD');
	is(join(' ', git(qw( rev-parse HEAD )), id($f) =~ /(\S+)\z/), "$head z", '... and nothing is written');
	spew('.git/index.lock', '');
	(undef, $err) = mkident('-a', '-i', 'Id.user:no', $f);
	like($err, qr/cannot lock the index/, 'a locked index');
	is(join(' ', glob '.git/*.lock *.tmp .git/*.tmp sub?dir/*.tmp'), '.git/index.lock', '... whose lock is not removed');
	unlink '.git/index.lock';
}
foreach ([ '-Zp' ], [ qw( -Za -i Id:x ) ], [ qw( -a -x Id ) ], [ qw( -a -o x -i Id:x ) ]) {
	is((mkident(@$_, $f))[2], 2, "usage: @$_");
}
