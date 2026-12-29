use 5.008;
use strict;
use warnings;
use ExtUtils::MakeMaker;
use File::ShareDir::Install qw(install_share);

my %WriteMakefileArgs = (
	NAME             => 'Rev-Ident',
	AUTHOR           => q{rapidcow},
	VERSION_FROM     => 'lib/RdKw/Rev/Ident.pm',
	ABSTRACT_FROM    => 'lib/RdKw/Rev/Ident.pm',
	LICENSE          => 'gpl_3',
	MIN_PERL_VERSION => '5.008',
	CONFIGURE_REQUIRES => {
		'ExtUtils::MakeMaker' => '0',
		'File::ShareDir::Install' => '0',
	},
	TEST_REQUIRES => {
		'Test::More' => '0.88',
	},
	PREREQ_PM => {
		'version' => '0.9913',
		'Encode' => '0',
		'Exporter' => '0',
		'Fcntl' => '0',
		'File::Basename' => '0',
		'File::Spec' => '0',
		'File::Temp' => '0',
		'IO::Handle' => '0',
		'IPC::Open2' => '0',
		'POSIX' => '0',
		'RdKw::I18N::CodeSets' => '0',
		'Time::HiRes' => '0',
	},
	EXE_FILES => [
		'script/git-mkident',
		'script/mkident',
	],
	MAN1PODS => {
		'script/git-mkident' => 'blib/man1/git-mkident.1',
		'script/mkident' => 'blib/man1/mkident.1',
	},
	dist  => { COMPRESS => 'gzip -9f', SUFFIX => 'gz' },
	clean => { FILES => 'Rev-Ident-*' },
	test => { TESTS => 't/*.t' },
);

# Compatibility with old versions of ExtUtils::MakeMaker
unless (eval { ExtUtils::MakeMaker->VERSION('6.64'); 1; }) {
    my $test_requires = delete $WriteMakefileArgs{TEST_REQUIRES} || {};
    @{$WriteMakefileArgs{PREREQ_PM}}{keys %$test_requires} = values %$test_requires;
}

unless (eval { ExtUtils::MakeMaker->VERSION('6.55_03'); 1; }) {
    my $build_requires = delete $WriteMakefileArgs{BUILD_REQUIRES} || {};
    @{$WriteMakefileArgs{PREREQ_PM}}{keys %$build_requires} = values %$build_requires;
}

delete $WriteMakefileArgs{CONFIGURE_REQUIRES}
    unless eval { ExtUtils::MakeMaker->VERSION('6.52'); 1; };
delete $WriteMakefileArgs{MIN_PERL_VERSION}
    unless eval { ExtUtils::MakeMaker->VERSION('6.48'); 1; };
delete @WriteMakefileArgs{qw(META_ADD META_MERGE)}
    unless eval { ExtUtils::MakeMaker->VERSION('6.46'); 1; };
delete $WriteMakefileArgs{LICENSE}
    unless eval { ExtUtils::MakeMaker->VERSION('6.31'); 1; };

WriteMakefile(%WriteMakefileArgs);

package MY;

sub postamble
{
	my ($Me) = @_;
	my $command = '$(FULLPERLRUN)';
	File::ShareDir::Install::postamble($Me) . <<'MAKE_FRAG' .
EXTRA_TEST_FILES=	xt/*
xtest :: subdirs-test_dynamic
MAKE_FRAG
	$_[0]->test_via_harness($command, '$(EXTRA_TEST_FILES)');
}
