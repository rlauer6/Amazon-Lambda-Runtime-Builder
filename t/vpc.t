use strict;
use warnings;

use Amazon::Lambda::Runtime::Builder::VPC qw(vpc_configuration);
use English qw(-no_match_vars);
use Test::More;

########################################################################
subtest 'VPC configuration' => sub {
########################################################################
  my @subnets = qw(subnet-0123456789abcdef0 subnet-12345678);
  my @groups  = qw(sg-12345678 sg-0123456789abcdef0);

  is( vpc_configuration(), undef, 'no VPC is optional' );
  is_deeply(
    vpc_configuration( \@subnets, \@groups ),
    { SubnetIds => \@subnets, SecurityGroupIds => \@groups },
    'AWS VpcConfig structure'
  );
  is_deeply(
    vpc_configuration( [ $subnets[0] ], [ $groups[0] ] ),
    { SubnetIds => [ $subnets[0] ], SecurityGroupIds => [ $groups[0] ] },
    'single ID remains an array'
  );

  my @cases = (
    [ undef, \@groups, qr/subnet_ids.*non-empty list/ ],
    [ \@subnets, undef, qr/security_group_ids.*non-empty list/ ],
    [ [], \@groups, qr/subnet_ids.*non-empty list/ ],
    [ \@subnets, [], qr/security_group_ids.*non-empty list/ ],
    [ $subnets[0], \@groups, qr/subnet_ids.*non-empty list/ ],
    [ [ 'sg-12345678' ], \@groups, qr/invalid ID.*subnet_ids/ ],
    [ \@subnets, [ 'sg-xyz' ], qr/invalid ID.*security_group_ids/ ],
    [ [ $subnets[0], $subnets[0] ], \@groups, qr/duplicate ID.*subnet_ids/ ],
    [ [ map { sprintf 'subnet-%08x', $_ } 1 .. 17 ], \@groups, qr/at most 16/ ],
    [ \@subnets, [ map { sprintf 'sg-%08x', $_ } 1 .. 6 ], qr/at most 5/ ],
  );

  foreach my $case (@cases) {
    my ( $subnets, $groups, $expected ) = @{$case};

    eval { vpc_configuration( $subnets, $groups ); };
    like( $EVAL_ERROR, $expected, 'invalid VPC configuration rejected' );
  }

  done_testing;
};

done_testing;

1;
