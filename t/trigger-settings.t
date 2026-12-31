use strict;
use warnings;

use Amazon::Lambda::Runtime::Builder::Helper;
use Cwd qw(abs_path);
use English qw(-no_match_vars);
use File::Basename qw(dirname);
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use File::Which qw(which);
use Test::More;

########################################################################
package Local::AWS;
########################################################################

sub GetQueueAttributes { return $_[0]->{queue}; }

sub AUTOLOAD {
  my ( $self, $request ) = @_;

  my $name = our $AUTOLOAD;
  $name =~ s/.*:://xsm;

  return
    if $name eq 'DESTROY';

  $self->{$name} = $request;

  die "denied\n"
    if $self->{deny};

  return { Rules => [ { RuleArn => 'arn:rule' } ] };
}

########################################################################
package Local::Helper;
########################################################################

use parent -norequire, qw(Amazon::Lambda::Runtime::Builder::Helper);

sub get_args         { return @{ $_[0]->{args} }; }
sub get_region       { return 'us-east-1'; }
sub command          { return $_[0]->{command}; }
sub get_report_step  { return; }
sub _sqs             { return $_[0]->{aws}; }
sub _elbv2           { return $_[0]->{aws}; }
sub _sts_get_account { return '123456789012'; }

########################################################################
package main;
########################################################################

# Use the distribution under test, never an older installed share directory.
my $share = abs_path( dirname(__FILE__) . '/../share' );
my $dir   = tempdir( CLEANUP => 1 );
my $aws   = "$dir/aws";

########################################################################
sub slurp_file {
########################################################################
  my ($file) = @_;

  open my $fh, '<', $file
    or return q{};

  local $RS = undef;

  return scalar <$fh> // q{};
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
# Returns the request, the exit status and the output
########################################################################
sub helper {
########################################################################
  my ( $command, $method, $args, %aws ) = @_;

  my $client = bless {%aws}, 'Local::AWS';
  my $helper = bless { args => $args, aws => $client, command => $command }, 'Local::Helper';

  open my $stdout, '>&', \*STDOUT      or die $OS_ERROR;
  open my $stderr, '>&', \*STDERR      or die $OS_ERROR;
  open STDOUT,     '>',  "$dir/stdout" or die $OS_ERROR;
  open STDERR,     '>',  "$dir/stderr" or die $OS_ERROR;

  my $status = eval { $helper->$method; };

  open STDOUT, '>&', $stdout or die $OS_ERROR;
  open STDERR, '>&', $stderr or die $OS_ERROR;

  return ( $client, $status, slurp_file("$dir/stdout") );
}

########################################################################
subtest 'commands' => sub {
########################################################################
  my %queue = (
    queue => {
      Attributes => {
        QueueArn               => 'arn:dlq',
        VisibilityTimeout      => '600',
        MessageRetentionPeriod => '86400',
        RedrivePolicy          => '{"deadLetterTargetArn":"arn:dlq","maxReceiveCount":5}',
      }
    }
  );

  my ( $client, $status, $output )
    = helper( 'set-queue-attributes', 'cmd_sqs_set_queue_attributes', [qw(q timeout:60 retention:120)] );
  is( $status, 0, 'set-queue-attributes' );
  is_deeply( $client->{SetQueueAttributes}->{Attributes},
    { VisibilityTimeout => 60, MessageRetentionPeriod => 120 }, 'attributes' );

  foreach my $invalid ( 'timeout:x', 'timeuot:1', 'receive_count:1' ) {
    ( $client, $status ) = helper( 'set-queue-attributes', 'cmd_sqs_set_queue_attributes', [ 'q', $invalid ] );
    ok( !defined $status && !$client->{SetQueueAttributes}, "$invalid is an error" );
  }

  foreach
    my $command ( [ 'cmd_sqs_set_queue_attributes', 'q', 'timeout:60' ], [ 'cmd_sqs_set_queue_redrive_policy', qw(q dlq 3) ] ) {
    my ( $method, @args ) = @{$command};

    ( $client, $status ) = helper( 'set', $method, \@args, %queue );
    is( $status, 0, "$method: exit status" );

    ( $client, $status ) = helper( 'set', $method, \@args, %queue, deny => 1 );
    isnt( $status, 0, "$method: exit status if AWS refuses" );
  }

  my $method = 'cmd_sqs_compare_queue_attributes';
  ( $client, $status, $output ) = helper( 'compare', $method, [qw(q timeout:600 retention:86400 receive_count:5)], %queue );
  is( $output, q{}, 'compare-queue-attributes: no difference' );

  ( $client, $status, $output ) = helper( 'compare', $method, [qw(q timeout:360 retention:86400 receive_count:3)], %queue );
  is(
    $output,
    "q: receive_count is 5, but your configuration has 3. The queue was not changed.\n"
      . "q: timeout is 600, but your configuration has 360. The queue was not changed.\n",
    'compare-queue-attributes: differences'
  );

  ($client) = helper( 'set-alb-rule-priority', 'cmd_elbv2_set_alb_rule_priority', [qw(arn:rule 10)] );
  is_deeply(
    $client->{SetRulePriorities},
    { RulePriorities => [ { RuleArn => 'arn:rule', Priority => 10 } ] },
    'set-alb-rule-priority'
  );

  # ModifyRule does not have a priority
  ($client) = helper( 'modify-alb-listener-rule', 'cmd_elbv2_create_alb_listener_rule', [qw(arn:rule arn:tg path:^/x)] );
  is_deeply( [ sort keys %{ $client->{ModifyRule} } ], [qw(Actions Conditions RuleArn)], 'modify-alb-listener-rule' );

  ($client)
    = helper( 'create-alb-listener-rule', 'cmd_elbv2_create_alb_listener_rule', [qw(arn:l arn:tg path:^/x priority:7)] );
  is( $client->{CreateRule}->{Priority}, 7, 'create-alb-listener-rule' );
};

########################################################################
# The stand-in keeps each thing in a file, like AWS. A project is a
# machine: a new one has no cache.
########################################################################
make_path( "$dir/bin", $aws );

write_file( "$dir/bin/alr-helper", <<"END_OF_SCRIPT" );
#!/bin/bash
cd "$aws"
[[ "\$1" = report-step ]] && exit 0
[[ "\$1" = report-output ]] && exec cat
[[ "\$1" = --report-step ]] && shift 2
echo "\$*" >> calls
value() { local a; for a in "\$@"; do [[ "\$a" = "\$name:"* ]] && echo "\${a#*:}"; done; }
[[ "\$1" = "\$DENY" ]] && { echo 'API ERROR(403): not authorized' >&2; exit 1; }
case "\$1" in
  describe-rule)            [[ -e rule ]] || { echo 'API ERROR(400): {"__type":"ResourceNotFoundException"}' >&2; exit 1; }; cat rule ;;
  put-rule-expression)      echo "{\\"ScheduleExpression\\":\\"\$3\\",\\"State\\":\\"\$4\\"}" > rule; echo '{"RuleArn":"arn:rule"}' ;;
  list-queues)              for q in queue-*; do echo "\\"https://sqs/1/\${q#queue-}\\""; done ;;
  create-queue|set-queue-attributes)
                            for name in timeout retention; do v=\$(value "\$@"); [[ -z "\$v" ]] || echo "\$name=\$v" >> "queue-\$2"; done
                            [[ "\$1" = set-queue-attributes ]] || echo "receive_count=\$(name=receive_count; value "\$@")" >> "queue-\$2" ;;
  set-queue-redrive-policy) echo "receive_count=\$4" >> "queue-\$2" ;;
  compare-queue-attributes) echo "compared \$2" ;;
  get-queue-attributes)     echo '{"Attributes":{"RedrivePolicy":"x"}}' ;;
  list-eventsource-mappings) echo "{\\"EventSourceMappings\\":[\$(cat mapping 2>/dev/null)]}" ;;
  create-eventsource-mappings|update-eventsource-mapping)
                            echo "{\\"UUID\\":\\"u\\",\\"BatchSize\\":\$(name=batch-size; value "\$@")}" | tee mapping ;;
  create-topic)             echo "{\\"TopicArn\\":\\"arn:\$2\\"}" ;;
  get-lambda-policy)        cat policy 2>/dev/null ;;
  add-permission)           echo "\\\\\\"\$6\\\\\\"" >> policy; echo '{}' ;;
  get-function-arn)         echo arn:function ;;
  get-subscription)         ;;
  subscribe)                echo '{"SubscriptionArn":"s"}' ;;
  list-buckets)             echo "\$2" ;;
  get-alb-target-group)     echo '{"TargetGroupArn":"arn:tg"}' ;;
  get-alb-listener-rule)    [[ "\$3" = target-group:arn:tg ]] && cat alb 2>/dev/null ;;
  create-alb-listener-rule) echo "{\\"RuleArn\\":\\"arn:rule\\",\\"Priority\\":\\"\${!##priority:}\\"}" | tee alb ;;
  modify-alb-listener-rule) echo "\$4" > path; cat alb ;;
  set-alb-rule-priority)    echo "{\\"RuleArn\\":\\"\$2\\",\\"Priority\\":\\"\$3\\"}" > alb ;;
  *)                        echo '{}' ;;
esac
exit 0
END_OF_SCRIPT

write_file( "$dir/bin/dnk", <<"END_OF_SCRIPT" );
#!$EXECUTABLE_NAME
use JSON::PP;
shift \@ARGV if \$ARGV[0] eq 'get';
my \$path = shift \@ARGV;
while (\@ARGV) { my (\$o, \$v) = splice \@ARGV, 0, 2; open STDIN, '<', \$v or exit 1 if \$o eq '-i'; }
my \$value = eval { decode_json( join q{}, <STDIN> ) };
foreach my \$key ( \$path =~ /(\\w+)/g ) { \$value = ref \$value eq 'ARRAY' ? \$value->[\$key] : \$value->{\$key}; }
print \$value // q{};
END_OF_SCRIPT

chmod 0755, "$dir/bin/alr-helper", "$dir/bin/dnk";

########################################################################
sub run_make {
########################################################################
  my ( $machine, $type, $target, @args ) = @_;

  my $project = "$dir/$machine";
  my $cache   = "$project/.cache/example";

  if ( !-d $project ) {
    make_path($cache);
    write_file( "$project/lambda.env",     q{} );
    write_file( "$project/example.tar.gz", q{} );
    write_file( "$project/Makefile",       "include $share/Makefile.mk\n" );
  }

  unlink "$aws/calls";

  my @command = (
    'make',
    '-s',
    '-C',
    $project,
    "FRAMEWORK_DIR=$share",
    "DIST_TARBALL=$project/example.tar.gz",
    qw(HANDLER_CLASS=Example FUNCTION_NAME=example AWS_ACCOUNT=1 REGION=us-east-1),
    "TRIGGER_TYPE=$type",
    ( map { ( '-o', "$cache/$_" ) } qw(lambda-function lambda-configuration alb-target-group-registration) ),
    @args,
    $target =~ /\A_/xsm ? $target : "$cache/$target"
  );

  my $pid = open my $fh, '-|' // die $OS_ERROR;

  if ( !$pid ) {
    open STDERR, '>&', \*STDOUT or die $OS_ERROR;
    exec @command or die $OS_ERROR;
  }

  my $output = do { local $RS = undef; <$fh> };
  close $fh;

  return ( $CHILD_ERROR >> 8, $output // q{}, slurp_file("$aws/calls") );
}

########################################################################
sub queue {
########################################################################
  my ($name) = @_;

  my %queue = slurp_file("$aws/queue-$name") =~ /^(\w+)=(\d+)$/xsmg;

  return \%queue;
}

local $ENV{PATH} = "$dir/bin:$ENV{PATH}";

delete local @ENV{
  qw(ALR_STATUS_FD AWS_REGION BATCH_SIZE BUCKET_NAME BUILDER_HOME DIST_NAME DIST_TARBALL LAMBDA_ENV MAKEFLAGS MAKELEVEL MFLAGS
    MODULE_NAME QUEUE_NAME REGION RULE_STATE SCHEDULE_EXPRESSION TOPIC_NAME)
};

SKIP: {
  skip 'GNU make required', 5
    if !which('make');

########################################################################
  subtest 'schedule' => sub {
########################################################################
    my @step = qw(eventbridge lambda-eventbridge-rule);

    my ( $status, $output, $calls ) = run_make( 'one', @step, 'SCHEDULE_EXPRESSION=rate(15 minutes)' );
    is( $status,                 0, 'new rule' ) or diag($output);
    is( slurp_file("$aws/rule"), qq({"ScheduleExpression":"rate(15 minutes)","State":"ENABLED"}\n), 'created' );

    ( $status, $output, $calls ) = run_make( 'one', @step, 'SCHEDULE_EXPRESSION=rate(15 minutes)' );
    is( $calls, q{}, 'no change: AWS is not called' );

    run_make( 'one', @step, 'SCHEDULE_EXPRESSION=rate(5 minutes)' );
    is( slurp_file("$aws/rule"), qq({"ScheduleExpression":"rate(5 minutes)","State":"ENABLED"}\n), 'changed' );

    run_make( 'two', @step, 'SCHEDULE_EXPRESSION=rate(7 minutes)' );
    is( slurp_file("$aws/rule"), qq({"ScheduleExpression":"rate(7 minutes)","State":"ENABLED"}\n), 'changed without a cache' );

    # disable-eventbridge-rule
    write_file( "$aws/rule", qq({"ScheduleExpression":"rate(7 minutes)","State":"DISABLED"}\n) );

    foreach my $machine (qw(two three)) {
      ( $status, $output ) = run_make( $machine, @step, 'SCHEDULE_EXPRESSION=rate(9 minutes)' );
      is(
        slurp_file("$aws/rule"),
        qq({"ScheduleExpression":"rate(9 minutes)","State":"DISABLED"}\n),
        "$machine: stays disabled"
      );
      like( $output, qr/example-rule\sis\sstill\sdisabled/xsm, "$machine: says so" );
    }

    run_make( 'two', @step, 'SCHEDULE_EXPRESSION=rate(9 minutes)', 'RULE_STATE=DISABLED' );
    run_make( 'two', @step, 'SCHEDULE_EXPRESSION=rate(9 minutes)', 'RULE_STATE=ENABLED' );
    like( slurp_file("$aws/rule"), qr/"State":"ENABLED"/xsm, 'enabled if you change RULE_STATE' );

    foreach my $deny (qw(describe-rule put-rule-expression)) {
      local $ENV{DENY} = $deny;
      ( $status, $output ) = run_make( 'two', @step, "SCHEDULE_EXPRESSION=$deny" );
      isnt( $status, 0, "$deny fails: so does make" );
      like( $output, qr/ERROR[(]403[)]/xsm, 'with the reason' );
    }

    ( $status, $output ) = run_make( 'two', @step, 'SCHEDULE_EXPRESSION=put-rule-expression' );
    like( slurp_file("$aws/rule"), qr/put-rule-expression/xsm, 'and it is tried again' );
  };

########################################################################
  subtest 'queue' => sub {
########################################################################
    my @step = qw(sqs lambda-sqs-trigger);

    my ( $status, $output, $calls ) = run_make( 'one', @step, qw(QUEUE_NAME=orders VISIBILITY_TIMEOUT=60 BATCH_SIZE=1) );
    is( $status, 0, 'new queue' ) or diag($output);
    is_deeply( queue('orders'), { timeout => 60, retention => 86400, receive_count => 3 }, 'created' );

    ( $status, $output, $calls ) = run_make( 'one', @step, qw(QUEUE_NAME=orders VISIBILITY_TIMEOUT=60 BATCH_SIZE=1) );
    is( $calls, q{}, 'no change: AWS is not called' );

    run_make( 'one', @step, qw(QUEUE_NAME=orders VISIBILITY_TIMEOUT=90 RECEIVE_COUNT=5 DLQ_RETENTION=600 BATCH_SIZE=10) );
    is_deeply( queue('orders'), { timeout => 90, retention => 86400, receive_count => 5 }, 'changed' );
    is( queue('orders-dlq')->{retention}, 600, 'so is its DLQ' );
    like( slurp_file("$aws/mapping"), qr/"BatchSize":10\b/xsm, 'and the batch size' );

    # a queue that was there before
    write_file( "$aws/queue-theirs",     "timeout=900\nretention=60\nreceive_count=9\n" );
    write_file( "$aws/queue-theirs-dlq", "retention=60\n" );

    foreach my $machine (qw(one two)) {
      ( $status, $output ) = run_make( $machine, @step, 'QUEUE_NAME=theirs' );
      is( $status, 0, "$machine: a queue that you had" ) or diag($output);
      is_deeply( queue('theirs'), { timeout => 900, retention => 60, receive_count => 9 }, "$machine: is not changed" );
      like( $output, qr/^compared\stheirs-dlq\n.*^compared\stheirs$/xsm, "$machine: but says what is different" );
    }

    run_make( 'two', @step, qw(QUEUE_NAME=theirs VISIBILITY_TIMEOUT=30) );
    is_deeply( queue('theirs'), { timeout => 30, retention => 86400, receive_count => 9 }, 'until you change a setting' );

    {
      local $ENV{DENY} = 'set-queue-attributes';
      ($status) = run_make( 'two', @step, qw(QUEUE_NAME=theirs VISIBILITY_TIMEOUT=40) );
      isnt( $status, 0, 'AWS refuses: make fails' );
    }

    run_make( 'two', @step, qw(QUEUE_NAME=theirs VISIBILITY_TIMEOUT=40) );
    is( queue('theirs')->{timeout}, 40, 'and it is tried again' );
  };

########################################################################
  subtest 'names and filters' => sub {
########################################################################
    unlink "$aws/policy";

    my ( $status, $output, $calls ) = run_make( 'one', qw(sns lambda-sns-trigger TOPIC_NAME=a) );
    is( $status, 0, 'topic' ) or diag($output);

    ( $status, $output, $calls ) = run_make( 'one', qw(sns lambda-sns-trigger TOPIC_NAME=b) );
    like( $calls, qr/^add-permission\s.*\sarn:b\n.*^subscribe\sarn:b\s/xsm, 'another topic' );

    run_make( 'one', qw(s3-direct lambda-s3-trigger BUCKET_NAME=files KEY_PREFIX=in/) );
    ( $status, $output, $calls ) = run_make( 'one', qw(s3-direct lambda-s3-trigger BUCKET_NAME=files KEY_PREFIX=new/) );
    like( $calls, qr/^put-bucket-notification\sfiles\s.*value:new\//xsm, 'another prefix' );
    unlike( $calls, qr/^add-permission/xsm, 'same bucket: no new permission' );

    ( $status, $output, $calls ) = run_make( 'one', qw(s3-direct lambda-s3-trigger BUCKET_NAME=file KEY_PREFIX=new/) );
    like( $calls, qr/^add-permission\s[^\n]*\sarn:aws:s3:::file\n.*^put-bucket-notification\sfile\s/xsm, 'another bucket' );

    run_make( 'one', qw(sqs log-group LOG_RETENTION=1) );
    ( $status, $output, $calls ) = run_make( 'one', qw(sqs log-group LOG_RETENTION=7) );
    like( $calls, qr/^put-retention-policy\s\S+\s7$/xsm, 'LOG_RETENTION' );

    run_make( 'one', qw(sqs lambda-concurrency CONCURRENCY=1) );
    ( $status, $output, $calls ) = run_make( 'one', qw(sqs lambda-concurrency CONCURRENCY=2) );
    like( $calls, qr/^put-function-concurrency\sexample\s2$/xsm, 'CONCURRENCY' );
  };

########################################################################
  subtest 'load balancer' => sub {
########################################################################
    my @step = qw(alb alb-listener-rule LISTENER_ARN=l);

    foreach my $machine (qw(one two)) {
      run_make( $machine, qw(alb alb-target-group LISTENER_ARN=l) );
    }

    my ( $status, $output ) = run_make( 'one', @step, qw(ALB_PATH=^/a RULE_PRIORITY=10) );
    is( $status, 0, 'new rule' ) or diag($output);
    like( slurp_file("$aws/alb"), qr/"Priority":"10"/xsm, 'created' );

    run_make( 'one', @step, qw(ALB_PATH=^/a RULE_PRIORITY=20) );
    like( slurp_file("$aws/alb"), qr/"Priority":"20"/xsm, 'priority' );

    # without a cache, and with another path
    my $calls;
    ( $status, $output, $calls ) = run_make( 'two', @step, qw(ALB_PATH=^/b RULE_PRIORITY=20) );
    is( slurp_file("$aws/path"), "path:^/b\n", 'path' );
    unlike( $calls, qr/^create-alb/xsm, 'is the same rule' );

    ( $status, $output, $calls ) = run_make( 'three', qw(alb _lambda-alb-teardown LISTENER_ARN=l) );
    like( $calls, qr/^delete-alb-listener-rule\sarn:rule\n.*^delete-alb-target-group\sarn:tg$/xsm, 'teardown without a cache' );
  };

########################################################################
  subtest 'quotes' => sub {
########################################################################
    my ( $status, $output ) = run_make( 'one', 'alb', 'alb-listener-rule.settings', q{ALB_PATH=^/it's} );
    is( $status, 0, 'in a setting' ) or diag($output);
    like( slurp_file("$dir/one/.cache/example/alb-listener-rule.settings"), qr/it's/xsm, 'are saved' );
  };
}

done_testing;

1;
