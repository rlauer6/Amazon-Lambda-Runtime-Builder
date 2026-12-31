use strict;
use warnings;

use Cwd qw(abs_path);
use English qw(-no_match_vars);
use File::Basename qw(dirname);
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use File::Which qw(which);
use Test::More;

plan skip_all => 'GNU make required'
  if !which('make');

# Use the distribution under test, never an older installed share directory.
my $share = abs_path( dirname(__FILE__) . '/../share' );
my $dir   = tempdir( CLEANUP => 1 );
my $cache = "$dir/.cache/example";

my $FUNCTION = 'arn:aws:lambda:us-east-1:123456789012:function:example';
my $TOPIC    = 'arn:aws:sns:us-east-1:123456789012';

########################################################################
sub slurp_file {
########################################################################
  my ($file) = @_;

  return q{}
    if !-e $file;

  open my $fh, '<', $file
    or die "$file: $OS_ERROR";

  local $RS = undef;

  my $content = <$fh>;

  close $fh;

  return $content // q{};
}

########################################################################
sub write_file {
########################################################################
  my ( $file, $text ) = @_;

  open my $fh, '>', $file
    or die "$file: $OS_ERROR";

  print {$fh} $text;

  return close $fh;
}

########################################################################
sub run_make {
########################################################################
  my ( $topic, @args ) = @_;

  unlink "$dir/calls";

  my $command = join q{ }, 'make', '-s', '-C', $dir, "FRAMEWORK_DIR=$share", "DIST_TARBALL=$dir/example.tar.gz",
    qw(TRIGGER_TYPE=sns HANDLER_CLASS=Example FUNCTION_NAME=example AWS_ACCOUNT=123456789012 REGION=us-east-1),
    "TOPIC_NAME=$topic", ( map { ( '-o', "$cache/$_" ) } qw(lambda-function lambda-configuration) ), @args, '2>&1';

  my $output = qx{$command};

  return ( $CHILD_ERROR >> 8, $output, slurp_file("$dir/calls") );
}

########################################################################
sub clean_cache {
########################################################################
  return unlink glob "$cache/*";
}

make_path( "$dir/bin", $cache );

# Keeps the policy and the subscriptions in files, like AWS
write_file( "$dir/bin/alr-helper", <<"END_OF_SCRIPT" );
#!/bin/bash
[[ "\$1" = report-step ]] && exit 0
[[ "\$1" = --report-step ]] && shift 2
echo "\$*" >> calls
if [[ "\$1" = "\$DENY" ]]; then echo 'API ERROR(403): not authorized' >&2; exit 1; fi
topic="\${2##*:}"
case "\$1" in
  create-topic)      echo "{\\"TopicArn\\":\\"$TOPIC:\$2\\"}" ;;
  get-lambda-policy) [[ -s policy ]] || { echo 'API ERROR(404): no policy' >&2; exit 1; }; cat policy ;;
  add-permission)    echo "{\\"Policy\\":\\"{\\\\\\"Principal\\\\\\":\\\\\\"\$5\\\\\\",\\\\\\"AWS:SourceArn\\\\\\":\\\\\\"\$6\\\\\\"}\\"}" >> policy ;;
  get-function-arn)  echo "$FUNCTION" ;;
  get-subscription)  grep -s "^{\\"SubscriptionArn\\":\\"$TOPIC:\$topic:.*\$3" subscriptions || true ;;
  subscribe)         echo "{\\"SubscriptionArn\\":\\"\$2:1\\",\\"Endpoint\\":\\"\${4#endpoint=}\\"}" | tee -a subscriptions ;;
  unsubscribe)       grep -v "\\"\$2\\"" subscriptions > left; mv left subscriptions ;;
esac
END_OF_SCRIPT

write_file( "$dir/bin/dnk", <<"END_OF_SCRIPT" );
#!$EXECUTABLE_NAME
use JSON::PP;
print decode_json( join q{}, <STDIN> )->{ \$ARGV[0] } // q{};
END_OF_SCRIPT

foreach my $file (qw(alr-helper dnk)) {
  chmod 0755, "$dir/bin/$file";
}

write_file( "$dir/lambda.env",     q{} );
write_file( "$dir/example.tar.gz", q{} );
write_file( "$dir/Makefile",       "include $share/Makefile.mk\n" );

local $ENV{PATH} = "$dir/bin:$ENV{PATH}";
delete local @ENV{
  qw(ALR_STATUS_FD AWS_REGION BUILDER_HOME DIST_NAME DIST_TARBALL LAMBDA_ENV MAKEFLAGS MAKELEVEL MFLAGS MODULE_NAME OVERLAY
    PLATFORM_IMAGE REGION TOPIC_NAME)
};

########################################################################
subtest 'new function' => sub {
########################################################################
  my ( $status, $output, $calls ) = run_make( 'orders-eu', 'lambda-sns-pipeline' );

  is( $status, 0, 'pipeline' )
    or diag($output);

  like(
    $calls,
    qr/^add-permission\sexample\ssns-trigger-orders-eu\slambda:InvokeFunction\ssns[.]amazonaws[.]com\s\Q$TOPIC\E:orders-eu$/xsm,
    'SNS may invoke the function'
  );
  like( $calls, qr/^subscribe\s\Q$TOPIC\E:orders-eu\sprotocol:lambda\sendpoint=\Q$FUNCTION\E$/xsm, 'subscribed' );
  like( slurp_file("$cache/lambda-sns-trigger"), qr/"\Q$TOPIC\E:orders-eu:1"/xsm,                  'subscription is saved' );

  ( $status, $output, $calls ) = run_make( 'orders-eu', 'lambda-sns-pipeline' );
  is( "$status$calls", 0, 'nothing to do the next time' );
};

########################################################################
subtest 'function that is already subscribed' => sub {
########################################################################
  clean_cache();

  my ( $status, $output, $calls ) = run_make( 'orders-eu', 'lambda-sns-pipeline' );

  is( $status, 0, 'pipeline' )
    or diag($output);

  unlike( $calls, qr/^(?:add-permission|subscribe)\s/xsm, 'nothing is added' );
  like( slurp_file("$cache/lambda-sns-trigger"), qr/"\Q$TOPIC\E:orders-eu:1"/xsm, 'subscription is saved' );
};

########################################################################
subtest 'another topic' => sub {
########################################################################
  clean_cache();

  # the ARN of the topic that it has begins with the ARN of this one
  my ( $status, $output, $calls ) = run_make( 'orders', 'lambda-sns-pipeline' );

  is( $status, 0, 'pipeline' )
    or diag($output);

  like( $calls, qr/^add-permission\s.*\s\Q$TOPIC\E:orders$/xm, 'it has its own permission' );
  like( $calls, qr/^subscribe\s\Q$TOPIC\E:orders\s/xsm,        'subscribed' );
};

########################################################################
subtest 'teardown' => sub {
########################################################################
  clean_cache();

  my ( $status, $output, $calls ) = run_make( 'orders', '_lambda-sns-teardown' );

  is( $status, 0, 'without a cache' )
    or diag($output);

  like( $calls, qr/^unsubscribe\s\Q$TOPIC\E:orders:1\n.*^delete-function\sexample$/xsm, 'unsubscribed first' );
  unlike( $calls, qr/^delete-topic/xsm, 'the topic is not deleted' );

  ( $status, $output, $calls ) = run_make( 'orders', '_lambda-sns-teardown' );

  is( $status, 0, 'no subscription' );
  unlike( $calls, qr/^unsubscribe/xsm, 'nothing to unsubscribe' );
  like( $calls, qr/^delete-function/xsm, 'the rest is deleted' );
};

########################################################################
subtest 'errors' => sub {
########################################################################
  foreach my $deny (qw(create-topic add-permission get-function-arn get-subscription subscribe)) {
    clean_cache();
    unlink "$dir/policy", "$dir/subscriptions";

    local $ENV{DENY} = $deny;

    my ( $status, $output ) = run_make( 'orders', 'lambda-sns-pipeline' );

    isnt( $status, 0, "$deny fails: so does make" );
    like( $output, qr/ERROR[(]403[)]/xsm, "$deny fails: with the reason" );
    ok( !-e "$cache/lambda-sns-trigger", "$deny fails: not done" );
  }
};

done_testing;

1;
