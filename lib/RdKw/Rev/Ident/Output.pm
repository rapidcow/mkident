package RdKw::Rev::Ident::Output;
# $Id: Rev/Ident/Output.pm v0.00_01 2026-12-30 04:11:26 -0600 gemini $

use 5.008;
use strict;
use warnings;

use version 0.9913;
our $VERSION = '0.00_01';
$VERSION = version->parse($VERSION);

=head1 NAME

Rev::Ident::Output - atomic file replacement

=head1 SYNOPSIS

    use RdKw::Rev::Ident::Output;

    my $out = RdKw::Rev::Ident::Output->stage($path, $bytes,
        name => $name, attrs => $input, mtime => $input);
    $out->commit;

=head1 DESCRIPTION

B<stage> writes a temporary file next to the target, and B<commit> renames it.
Several files can be staged before the first is replaced.  Paths are byte
strings; C<name> is the character string that messages use.

If the target is a symbolic link, the file that it points to is replaced.
A target that is not writable is an error.  A target that exists and is not a
regular file, such as F</dev/null>, is written directly.

The temporary file is F<NAME.XXXXXXXX.tmp>, where a leading dot in NAME
becomes C<_>.  It is removed on SIGHUP, SIGINT, SIGTERM, on an uncaught
exception, and at exit.  B<keep_track>, B<forget>, and B<cleanup> do this for
other temporary files.

The file gets the mode, owner, group, ACLs, and extended attributes of the
target.  If there is no target, it gets those of C<attrs>; if that is not given
either, it is created as L<perlfunc/open> would.  L<cp(1)> copies the ACLs and
extended attributes.  An attribute that cannot be copied is skipped.

=cut

use Fcntl qw( O_WRONLY O_NONBLOCK );
use File::Basename qw( basename dirname );
use File::Spec;
use File::Temp ();
use IO::Handle ();
use POSIX ();
use Time::HiRes ();

use RdKw::I18N::CodeSets::Functions qw( diag );

# A fork must not remove the files of its parent.
my $PID = $$;
my %TEMP;
my $guarded;

sub keep_track
{
	_guard();
	$TEMP{$_} = 1 foreach @_;
	return;
}

sub forget { delete @TEMP{@_}; return; }

sub cleanup
{
	return unless $$ == $PID;
	local ($!, $?);
	unlink $_ foreach keys %TEMP;
	%TEMP = ();
	return;
}

END { cleanup(); }

sub _guard
{
	return if $guarded++;
	foreach my $sig (qw( HUP INT TERM )) {
		# nohup(1) ignores SIGHUP, and so should we.
		next if defined $SIG{$sig} && $SIG{$sig} eq 'IGNORE';
		$SIG{$sig} = sub {
			cleanup();
			$SIG{$sig} = 'DEFAULT';
			kill $sig => $$;
		};
	}
	my $old = $SIG{__DIE__};
	$SIG{__DIE__} = sub {
		# $^S is false only if no eval would catch this.
		cleanup() if defined $^S && !$^S;
		$old->(@_) if ref $old eq 'CODE';
	};
}

# The file at the end of a chain of symbolic links.  It might not exist.
sub _follow
{
	my ($path, $name) = @_;
	foreach (1 .. 40) {
		-l $path or return $path;
		my $to = readlink $path;
		defined $to or die diag("cannot read link %q: %m", $name) . "\n";
		$path = File::Spec->file_name_is_absolute($to) ? $to
			: File::Spec->catfile(dirname($path), $to);
	}
	$! = POSIX::ELOOP();
	die diag("cannot follow %q: %m", $name) . "\n";
}

sub stage
{
	my ($class, $path, $bytes, %opt) = @_;
	my $self = bless {
		name => $opt{name},
		bytes => $bytes,
		path => _follow($path, $opt{name}),
	}, $class;
	$path = $self->{path};

	my $attrs = $opt{attrs};
	if (-e $path) {
		-d _ and die diag("cannot write %q: it should be a file", $self->{name}) . "\n";
		return $self unless -f _;
		sysopen my $fh, $path, O_WRONLY | O_NONBLOCK
			or die diag("cannot write %q: %m", $self->{name}) . "\n";
		close $fh;
		$attrs = $path;
	}

	(my $base = substr basename($path), 0, 200) =~ s/\A\./_/;
	$base =~ tr/A-Za-z0-9._-/_/c;
	my ($fh, $tmp) = eval {
		File::Temp::tempfile("$base.XXXXXXXX", SUFFIX => '.tmp',
			DIR => dirname($path), UNLINK => 0);
	} or die diag("cannot create a temporary file for %q: %m", $self->{name}) . "\n";
	keep_track($tmp);
	@{$self}{qw( tmp fh )} = ($tmp, $fh);
	binmode $fh;

	$self->_write;
	if (defined $attrs) {
		$self->_copy_attrs($attrs);
	} else {
		chmod 0666 & ~umask, $tmp
			or die diag("cannot chmod %q: %m", $tmp) . "\n";
	}
	$self->_set_mtime($opt{mtime});
	close $fh or $self->_fail;
	$self;
}

sub _fail
{
	my ($self) = @_;
	die diag("cannot write %q: %m", $self->{name}) . "\n";
}

sub _write
{
	my ($self) = @_;
	my $fh = $self->{fh};
	seek($fh, 0, 0) && truncate($fh, 0) or $self->_fail;
	print $fh $self->{bytes} or $self->_fail;
	defined $fh->flush or $self->_fail;
}

sub _copy_attrs
{
	my ($self, $from) = @_;
	my $tmp = $self->{tmp};
	# GNU cp can copy everything but the contents.
	return if _cp('--attributes-only', '--preserve=all', '--', $from, $tmp);
	# Other versions of cp, such as that of macOS, copy the contents too.
	_cp('-p', '--', $from, $tmp);
	$self->_write;

	my @st = stat $from or return;
	my $mode = $st[2] & 07777;
	unless (chown $st[4], $st[5], $tmp) {
		$mode &= (chown -1, $st[5], $tmp) ? ~04000 : ~06000;
	}
	chmod $mode, $tmp;
}

sub _cp
{
	my (@args) = @_;
	return 0 if $^O eq 'MSWin32';
	my $pid = fork;
	defined $pid or return 0;
	unless ($pid) {
		open STDERR, '>', File::Spec->devnull;
		open STDOUT, '>', File::Spec->devnull;
		no warnings 'exec';
		exec { 'cp' } 'cp', @args or POSIX::_exit(127);
	}
	local $?;
	waitpid $pid, 0;
	$? == 0;
}

sub _set_mtime
{
	my ($self, $from) = @_;
	my $tmp = $self->{tmp};
	unless (defined $from) {
		utime undef, undef, $tmp;
		return;
	}
	my @want = Time::HiRes::stat($from);
	my @have = Time::HiRes::stat($tmp);
	# cp keeps nanoseconds, which a floating-point number would lose.
	return if @want && @have && $want[8] == $have[8] && $want[9] == $have[9];
	# Old versions of Time::HiRes have no utime, and it dies if the system has
	# none.
	# Time::HiRes::utime has prototype ($$@), so pass scalars, not a slice.
	my $ok = @want && (eval { Time::HiRes::utime($want[8], $want[9], $tmp); }
		|| utime($want[8], $want[9], $tmp));
	$ok or die diag("cannot copy the times of %q: %m", $self->{name}) . "\n";
}

sub commit
{
	my ($self) = @_;
	if (defined $self->{tmp}) {
		rename $self->{tmp}, $self->{path}
			or die diag("cannot replace %q: %m", $self->{name}) . "\n";
		forget($self->{tmp});
		return;
	}
	open my $fh, '>', $self->{path} or $self->_fail;
	binmode $fh;
	print $fh $self->{bytes} or $self->_fail;
	close $fh or $self->_fail;
	return;
}

=head1 SEE ALSO

L<mkident(1)>

=cut

1;
