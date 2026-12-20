use strict;
use warnings;

use Amazon::Lambda::Runtime::Builder;
use Amazon::Lambda::Runtime::Builder::Helper;
use Cwd qw(abs_path getcwd);
use English qw(-no_match_vars);
use File::Path qw(make_path);
use File::ShareDir qw(dist_dir);
use File::Temp qw(tempdir);
use File::Which qw(which);
use Test::More;
use YAML::Tiny;

########################################################################
package Local::Logger;
########################################################################

sub info { return; }

########################################################################
package Local::Builder;
########################################################################

use parent -norequire, qw(Amazon::Lambda::Runtime::Builder);

sub get_dist_dir { return $_[0]->{dist_dir}; }
sub get_config_file { return $_[0]->{config_file}; }
sub get_logger { return bless {}, 'Local::Logger'; }

sub _load_from_cache {
  my ($self) = @_;

  return $self->{cache};
}

########################################################################
package Local::Lambda;
########################################################################

sub CreateFunction {
  my ( $self, $config ) = @_;

  $self->{create} = $config;
  return { FunctionName => $config->{FunctionName} };
}

sub UpdateFunctionConfiguration {
  my ( $self, $config ) = @_;

  $self->{update} = $config;
  return { LastUpdateStatus => 'InProgress' };
}

sub GetFunction {
  my ($self) = @_;

  return {
    Configuration => {
      State            => 'Active',
      LastUpdateStatus => $self->{failed} && $self->{update} ? 'Failed' : 'Successful',
    }
  };
}

sub GetFunctionConfiguration {
  my ($self) = @_;

  return { %{ $self->{update} }, LastUpdateStatus => 'Successful' };
}

########################################################################
package Local::IAM;
########################################################################

sub AttachRolePolicy {
  my ( $self, $policy ) = @_;

  push @{ $self->{attached} }, $policy->{PolicyArn};
  return {};
}

########################################################################
package Local::Helper;
########################################################################

use parent -norequire, qw(Amazon::Lambda::Runtime::Builder::Helper);
use English qw(-no_match_vars);

sub get_args { return @{ $_[0]->{args} }; }
sub get_timeout { return 30; }
sub get_wait { return 1; }
sub _lambda { return $_[0]->{lambda}; }
sub _iam { return $_[0]->{iam}; }
sub _iam_get_role { return { Role => { Arn => 'arn:aws:iam::123456789012:role/example' } }; }
sub cmd_iam_list_attached_policies { return $_[0]->{iam}->{attached}; }

sub _handle_response {
  my ( $self, $response ) = @_;

  die $EVAL_ERROR
    if $EVAL_ERROR;
  return $response;
}

########################################################################
package main;
########################################################################

my $share = -f 'share/lambda-mapping.yml'
  ? abs_path('share')
  : dist_dir('Amazon-Lambda-Runtime-Builder');

my $dir = tempdir( CLEANUP => 1 );

my $builder = bless {
  dist_dir    => $share,
  config_file => "$dir/lambda.env",
}, 'Local::Builder';

my @subnets = qw(subnet-0123456789abcdef0 subnet-12345678);
my @groups  = qw(sg-12345678);

########################################################################
sub write_file {
########################################################################
  my ( $file, $content ) = @_;

  open my $fh, '>', $file or die "$file: $!";
  print {$fh} $content;
  close $fh;

  return;
}

########################################################################
subtest 'VPC configuration round trip' => sub {
########################################################################
  my $config = {
    image   => { handler => 'Example::Handler' },
    lambda  => { name => 'example', vpc => { subnet_ids => \@subnets, security_group_ids => \@groups } },
    trigger => { type => 'sqs' },
  };

  YAML::Tiny->new($config)->write("$dir/lambda.yml");
  $builder->_generate_lambda_env;

  my %env = $builder->_read_lambda_env;
  is( $env{VPC_SUBNET_IDS}, join( q{,}, @subnets ), 'subnet list' );
  is( $env{VPC_SECURITY_GROUP_IDS}, $groups[0], 'security group list' );

  unlink "$dir/lambda.yml";
  $builder->cmd_generate_yaml;
  my $round_trip = YAML::Tiny->read("$dir/lambda.yml")->[0];
  is_deeply( $round_trip->{lambda}->{vpc}, $config->{lambda}->{vpc}, 'round-trip VPC lists' );

  # A malformed replacement must not be silently accepted.
  delete $config->{lambda}->{vpc}->{security_group_ids};
  YAML::Tiny->new($config)->write("$dir/lambda.yml");
  eval { $builder->_generate_lambda_env; };
  like( $EVAL_ERROR, qr/lambda.vpc/, 'missing security groups rejected' );
  my %old_env = $builder->_read_lambda_env;
  is( $old_env{VPC_SECURITY_GROUP_IDS}, $groups[0], 'invalid configuration did not overwrite env' );

  delete $config->{lambda}->{vpc};
  YAML::Tiny->new($config)->write("$dir/lambda.yml");
  $builder->_generate_lambda_env;
  %env = $builder->_read_lambda_env;
  ok( !exists $env{VPC_SUBNET_IDS}, 'no default VPC' );
  ok( !exists $env{VPC_SECURITY_GROUP_IDS}, 'no default groups' );

  eval { $builder->_vpc_from_env( { VPC_SUBNET_IDS => $subnets[0] } ); };
  like( $EVAL_ERROR, qr/security_group_ids/, 'incomplete hand-written env rejected' );

  done_testing;
};

########################################################################
subtest 'Lambda API requests' => sub {
########################################################################
  my $lambda = bless {}, 'Local::Lambda';
  my $iam    = bless { attached => [] }, 'Local::IAM';
  my $helper = bless { lambda => $lambda, iam => $iam }, 'Local::Helper';

  my @params = (
    'vpc-config:subnet-ids:@' . join( q{,}, @subnets ),
    'vpc-config:security-group-ids:@' . join( q{,}, @groups ),
  );

  my $expected = { SubnetIds => \@subnets, SecurityGroupIds => \@groups };

  # Isolate lambda-handler.env from the developer's current project.
  my $cwd = getcwd();
  chdir $dir or die "chdir: $OS_ERROR";

  $helper->{args} = [ 'example', 'example-role', 'example-image', @params ];
  $helper->cmd_lambda_create_function;
  is_deeply( $lambda->{create}->{VpcConfig}, $expected, 'create with VPC' );
  is( $lambda->{create}->{PackageType}, 'Image', 'image Lambda' );

  $helper->{args} = [ 'example', 'memory-size:256', 'timeout:60', @params ];
  my $response = $helper->cmd_lambda_update_function_configuration;
  is_deeply( $lambda->{update}->{VpcConfig}, $expected, 'update with VPC' );
  is( $lambda->{update}->{MemorySize}, 256, 'memory retained' );
  is( $response->{LastUpdateStatus}, 'Successful', 'completed configuration returned' );

  # No VPC fields means leave an existing attachment unchanged.
  $helper->{args} = [ 'example', 'timeout:60' ];
  $helper->cmd_lambda_update_function_configuration;
  ok( !exists $lambda->{update}->{VpcConfig}, 'no implicit detach' );

  $helper->{args} = [ 'example', 'example-role', 'example-image' ];
  $helper->cmd_lambda_create_function;
  ok( !exists $lambda->{create}->{VpcConfig}, 'ordinary creation unchanged' );

  delete $lambda->{update};
  $helper->{args} = [ 'example', $params[0] ];
  eval { $helper->cmd_lambda_update_function_configuration; };
  like( $EVAL_ERROR, qr/security_group_ids/, 'incomplete update rejected' );
  ok( !exists $lambda->{update}, 'invalid update did not reach AWS' );

  $lambda->{failed} = 1;
  $helper->{args} = [ 'example', @params ];
  eval { $helper->cmd_lambda_update_function_configuration; };
  like( $EVAL_ERROR, qr/update did not complete/, 'asynchronous failure propagated' );

  # Existing policies file remains unmodified; an ARN may be supplied
  # in addition to its contents.
  my $basic = 'arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole';
  my $vpc   = 'arn:aws:iam::aws:policy/service-role/AWSLambdaVPCAccessExecutionRole';

  write_file( "$dir/policies", "$basic\n$vpc\n" );
  $helper->{args} = [ 'example-role', "$dir/policies", $vpc ];
  $helper->cmd_iam_attach_role_policy;
  is_deeply( $iam->{attached}, [ $basic, $vpc ], 'VPC policy attached once' );

  chdir $cwd or die "chdir: $OS_ERROR";

  done_testing;
};

########################################################################
subtest 'VPC deployment reporting' => sub {
########################################################################
  $builder->{cache} = {
    'lambda-configuration' => { VpcConfig => {
      VpcId            => 'vpc-12345678',
      SubnetIds        => \@subnets,
      SecurityGroupIds => \@groups,
    } },
    'lambda-role' => { Role => {} },
    'log-group'   => { logGroups => [ {} ] },
  };

  my $deployment = $builder->_get_common_deployment($dir);

  is_deeply(
    $deployment->{lambda}->{configuration}->{vpc},
    { id => 'vpc-12345678', subnet_ids => \@subnets, security_group_ids => \@groups },
    'deployed network reported'
  );

  delete $builder->{cache}->{'lambda-configuration'}->{VpcConfig};
  $deployment = $builder->_get_common_deployment($dir);
  ok( !exists $deployment->{lambda}->{configuration}->{vpc}, 'non-VPC deployment unchanged' );

  done_testing;
};

########################################################################
subtest 'VPC pipeline' => sub {
########################################################################
  plan skip_all => 'GNU make required'
    if !which('make');

  my $project = "$dir/make";
  make_path($project);
  write_file( "$project/Makefile", "include $share/Makefile.mk\n" );
  foreach my $name (qw(lambda.env cpanfile policies example.tar.gz)) {
    write_file( "$project/$name", q{} );
  }

  local $ENV{VPC_SUBNET_IDS};
  local $ENV{VPC_SECURITY_GROUP_IDS};
  delete @ENV{qw(VPC_SUBNET_IDS VPC_SECURITY_GROUP_IDS)};

  my %events = (
    sqs         => 'create-eventsource-mappings',
    's3-sqs'    => 'create-eventsource-mappings',
    's3-direct' => 'put-bucket-notification',
    sns         => 'subscribe',
    eventbridge => 'put-lambda-target',
    alb         => 'register-alb-target',
  );

  foreach my $type ( sort keys %events ) {
    foreach my $vpc ( 0, 1 ) {
      my @vpc = $vpc ? ( 'VPC_SUBNET_IDS=' . join( q{,}, @subnets ), 'VPC_SECURITY_GROUP_IDS=' . join( q{,}, @groups ) ) : ();

      open my $fh, '-|', 'make', '-n', '-C', $project,
        "FRAMEWORK_DIR=$share", "TRIGGER_TYPE=$type", 'HANDLER_CLASS=Example',
        'FUNCTION_NAME=example', "DIST_TARBALL=$project/example.tar.gz",
        'AWS_ACCOUNT=123456789012', 'BUCKET_NAME=example-bucket',
        'LISTENER_ARN=arn:aws:elasticloadbalancing:us-east-1:123456789012:listener/app/example',
        @vpc, 'lambda-pipeline' or die "make: $OS_ERROR";

      my $output = join q{}, <$fh>;
      ok( close $fh, "$type pipeline (VPC=$vpc)" );

      if ($vpc) {
        like( $output, qr/AWSLambdaVPCAccessExecutionRole.*create-function/s, 'policy before create' );
        like( $output, qr/create-function[^\n]+vpc-config:subnet-ids:/, 'create receives subnets' );
        like( $output, qr/update-function-configuration[^\n]*\\\n[^\n]*vpc-config:security-group-ids:/, 'update receives groups' );
        my $event = $events{$type};
        like( $output, qr/update-function-configuration.*\Q$event\E/s, 'configuration before trigger' );
      }
      else {
        unlike( $output, qr/AWSLambdaVPCAccessExecutionRole|vpc-config:/, 'ordinary deployment unchanged' );
      }
    }
  }

  done_testing;
};

done_testing;

1;
