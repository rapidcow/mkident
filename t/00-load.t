#!perl
#
# t/00-load.t - basic load

use 5.008;
use strict;
use warnings;
use Test::More tests => 4;

BEGIN {
	my @module = qw(
		RdKw::Rev::Ident
		RdKw::Rev::Ident::Output
		RdKw::Rev::Ident::App
		RdKw::Rev::Ident::Git
	);
	foreach my $module (@module) {
		use_ok( $module ) or BAIL_OUT;
	}
}
diag( "Testing RdKw::Rev::Ident $RdKw::Rev::Ident::VERSION, Perl $], $^X" );
