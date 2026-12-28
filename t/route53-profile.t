use strict;
use warnings;

use Amazon::Credentials;
use Amazon::Lambda::Runtime::Builder;
use Amazon::Lambda::Runtime::Builder::Helper;
use English qw(-no_match_vars);
use File::Temp qw(tempdir);
use Test::More;

########################################################################
package Amazon::API::Route53;
########################################################################

# Records the credentials that would be used. There is one zone, in the
# account that manages DNS.
our @KEYS;

BEGIN { $INC{'Amazon/API/Route53.pm'} = __FILE__; }

sub new {
  my ( $class, %args ) = @_;

  return bless { key => $args{credentials} ? $args{credentials}->get_aws_access_key_id : 'default' }, $class;
}

sub ListHostedZonesByName {
  my ($self) = @_;

  push @KEYS, $self->{key};

  return { HostedZones => $self->{key} eq 'DNSKEY' ? [ { Id => '/hostedzone/Z1', Name => 'example.com.' } ] : [] };
}

sub ListResourceRecordSets { return { ResourceRecordSets => [] }; }
sub ChangeResourceRecordSets { push @KEYS, "change:$_[0]->{key}"; return {}; }

########################################################################
package main;
########################################################################

my $dir = tempdir( CLEANUP => 1 );
mkdir "$dir/.aws";

open my $fh, '>', "$dir/.aws/credentials"
  or die $OS_ERROR;

print {$fh} <<'END_CREDENTIALS';
[lambda]
aws_access_key_id = LAMBDAKEY
aws_secret_access_key = x

[dns]
aws_access_key_id = DNSKEY
aws_secret_access_key = x
END_CREDENTIALS

close $fh;

# Credentials in the environment must not be used for DNS by mistake.
local %ENV = (
  %ENV,
  HOME                        => $dir,
  AWS_SHARED_CREDENTIALS_FILE => "$dir/.aws/credentials",
  AWS_CONFIG_FILE             => "$dir/.aws/config",
  AWS_PROFILE                 => 'lambda',
  AWS_ACCESS_KEY_ID           => 'ENVKEY',
  AWS_SECRET_ACCESS_KEY       => 'x',
);
delete $ENV{ROUTE53_PROFILE};

########################################################################
# Each run is a new process, like the command
########################################################################
sub helper {
########################################################################
  my (@args) = @_;

  my $pid = open my $in, '-|'
    // die $OS_ERROR;

  if ( !$pid ) {
    open STDERR, '>&', \*STDOUT
      or die $OS_ERROR;

    local @ARGV = @args;
    my $rc = Amazon::Lambda::Runtime::Builder::Helper->main;

    printf "\nkeys=%s rc=%s\n", join( q{,}, @KEYS ), $rc;
    exit 0;
  }

  my $output = do { local $RS = undef; <$in> };
  close $in;

  return $output;
}

########################################################################
subtest 'alr-helper' => sub {
########################################################################
  like( helper(qw(get-hosted-zone example.com)), qr/use\s--route53-profile.*keys=default\src=1/xsm, 'usual credentials, and a hint' );

  foreach my $option (qw(--route53-profile --dns-profile)) {
    like( helper( $option, qw(dns get-hosted-zone example.com) ), qr/"Z1".*keys=DNSKEY\src=0/xsm, $option );
  }

  like( helper(qw(--route53-profile dns create-mx-record example.com)), qr/keys=DNSKEY,change:DNSKEY\src=0/xsm, 'changes too' );

  {
    local $ENV{ROUTE53_PROFILE} = 'dns';
    like( helper(qw(get-hosted-zone example.com)), qr/keys=DNSKEY\src=0/xsm, 'ROUTE53_PROFILE' );
    like( helper(qw(--route53-profile lambda get-hosted-zone example.com)),
      qr/Route\s53\sprofile:\slambda.*keys=LAMBDAKEY\src=1/xsm, 'the option wins' );
  }

  my $output = helper(qw(--route53-profile typo create-mx-record example.com));
  like( $output, qr/no\sAWS\scredentials\sfor\sthe\sRoute\s53\sprofile\stypo/xsm, 'a profile that does not exist' );
  like( $output, qr/keys=\src=1/xsm, 'is an error, not a reason to use other credentials' );

  done_testing;
};

########################################################################
subtest 'alr-builder' => sub {
########################################################################
  my $builder = bless {}, 'Amazon::Lambda::Runtime::Builder';

  my $output = q{};

  local @ENV{qw(ROUTE53_PROFILE REGION)} = qw(dns us-east-1);

  open my $out, '>', \$output
    or die $OS_ERROR;

  my $stdout = select $out;
  $builder->_render_mx_records('help@example.com');
  select $stdout;

  like(
    $output,
    qr/alr-helper\s--region\sus-east-1\s--route53-profile\sdns\screate-mx-record\sexample[.]com/xsm,
    'the command it shows has the profile'
  );
  is_deeply( \@KEYS, ['DNSKEY'], 'and it looked in that account' );

  done_testing;
};

done_testing;

1;
