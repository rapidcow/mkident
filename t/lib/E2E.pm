package E2E;
#
# t/lib/E2E.pm - run a built script in a temporary directory

use strict;
use warnings;

use Cwd ();
use File::Spec;
use File::Temp qw( tempdir );
use POSIX ();
use TestPaths qw( perl5lib );

use Exporter ();
our @ISA = qw( Exporter );
our @EXPORT_OK = qw( enter capture slurp spew );

my $cwd = Cwd::getcwd();
my $io;

# File::Temp cannot remove the directory that we are standing in.
END { chdir $cwd; }

# Go to a new directory, with an environment that does not depend on the user.
sub enter
{
	$ENV{PERL5LIB} = perl5lib();
	$ENV{LC_ALL} = 'C';
	$ENV{TZ} = 'UTC';
	delete @ENV{grep { /\AGIT_/ } keys %ENV};
	$io = tempdir(CLEANUP => 1);
	my $dir = tempdir(CLEANUP => 1);
	chdir $dir or die "$dir: $!";
	$dir;
}

# Run a command with bytes as its input.  Return its output, its messages, and
# its exit status, which is 127 if there is no such command.
sub capture
{
	my ($in, @cmd) = @_;
	my ($fin, $fout, $ferr) = map { File::Spec->catfile($io, $_) } qw( in out err );
	spew($fin, $in);
	my $pid = fork;
	defined $pid or die "fork: $!";
	unless ($pid) {
		open STDIN, '<', $fin or die "$fin: $!";
		open STDOUT, '>', $fout or die "$fout: $!";
		open STDERR, '>', $ferr or die "$ferr: $!";
		no warnings 'exec';
		exec { $cmd[0] } @cmd or POSIX::_exit(127);
	}
	waitpid $pid, 0;
	my $status = ($? & 127) ? "signal @{[ $? & 127 ]}" : $? >> 8;
	(slurp($fout), slurp($ferr), $status);
}

sub slurp
{
	my ($file) = @_;
	open my $fh, '<', $file or die "$file: $!";
	binmode $fh;
	my $s = do { local $/; <$fh>; };
	defined $s ? $s : '';
}

sub spew
{
	my ($file, $bytes) = @_;
	open my $fh, '>', $file or die "$file: $!";
	binmode $fh;
	print $fh $bytes or die "$file: $!";
	close $fh or die "$file: $!";
}

1;
