package TestPaths;
#
# t/lib/TestPaths.pm - where the built scripts and modules are

use strict;
use warnings;
use Test::More ();

use Exporter ();
our @ISA = qw( Exporter );
our @EXPORT_OK = qw( script_path perl5lib );

use Config;
use Cwd qw( abs_path );
use File::Basename qw( dirname );
use File::Spec;

# Resolve while loading, before a test changes to its temporary directory.
my $root = abs_path(File::Spec->catdir(dirname(__FILE__), '..', '..'));

sub script_path
{
	my ($name) = @_;
	my $script = File::Spec->catfile($root, 'blib', 'script', $name);
	-f $script or Test::More::plan(skip_all => 'not built: perl Makefile.PL && make');
	$script;
}

sub perl5lib
{
	join $Config{path_sep}, map { abs_path($_) } grep { defined && !ref && -d } @INC;
}

1;
