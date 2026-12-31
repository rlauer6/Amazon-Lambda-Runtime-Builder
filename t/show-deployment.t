use strict;
use warnings;

use Amazon::Lambda::Runtime::Builder;
use Cwd qw(abs_path);
use English qw(-no_match_vars);
use File::Basename qw(dirname);
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use JSON;
use Test::More;

########################################################################
package Local::Events;
########################################################################

our ( $RULE, $ERROR );

sub DescribeRule {
  die $ERROR
    if $ERROR;

  return { %{$RULE}, Name => $_[1]->{Name} };
}

########################################################################
package Local::Logger;
########################################################################

sub info { return; }

########################################################################
package Local::Builder;
########################################################################

use parent -norequire, qw(Amazon::Lambda::Runtime::Builder);

our $SHARE;

sub get_args           { return; }
sub get_config_file    { return 'lambda.env'; }
sub get_dist_dir       { return $SHARE; }
sub get_json           { return $_[0]->{json}; }
sub get_log_level      { return 'info'; }
sub get_logger         { return bless {}, 'Local::Logger'; }
sub _events            { return bless {}, 'Local::Events'; }
sub _s3                { die "no S3 here\n"; }
sub _ses               { die "no SES here\n"; }
sub _render_mx_records { return; }
sub _remaining_dns     { return; }

########################################################################
package main;
########################################################################

my $share = abs_path( dirname(__FILE__) . '/../share' );
my $dir   = tempdir( CLEANUP => 1 );

$Local::Builder::SHARE = $share;
my $arn = 'arn:aws:%s:us-east-1:123456789012:%s';

########################################################################
sub read_file {
########################################################################
  my ($file) = @_;

  open my $fh, '<', $file or die "$file: $OS_ERROR";
  local $RS = undef;

  return scalar <$fh>;
}

########################################################################
sub save {
########################################################################
  my (%files) = @_;

  foreach my $name ( keys %files ) {
    open my $fh, '>', "$dir/$name" or die "$name: $OS_ERROR";
    print {$fh} ref $files{$name} ? encode_json( $files{$name} ) : "$files{$name}\n";
    close $fh;
  }

  return;
}

########################################################################
sub show {
########################################################################
  my ($json) = @_;

  open my $stdout, '>&', \*STDOUT      or die $OS_ERROR;
  open STDOUT,     '>',  "$dir/output" or die $OS_ERROR;

  my $status = eval { ( bless { json => $json }, 'Local::Builder' )->cmd_show_deployment; };
  my $err    = $EVAL_ERROR;

  open STDOUT, '>&', $stdout or die $OS_ERROR;

  is( $err, q{}, 'no error' );

  my $output = read_file("$dir/output");

  return $json ? decode_json($output)->{trigger} : $output;
}

# what a build saves
save(
  'lambda-configuration' => {
    FunctionName => 'mine',
    FunctionArn  => sprintf( $arn, lambda => 'function:mine' ),
    MemorySize   => 128,
    Timeout      => 30,
    State        => 'Active'
  },
  'lambda-role'             => { Role => { RoleName => 'mine-role', Arn => 'arn:role' } },
  'lambda-managed-policies' => {},
  'lambda-inline-policies'  => [],
  'log-group'               => { logGroups => [ { logGroupName => '/aws/lambda/mine', retentionInDays => 1 } ] },
  'ecr-uri'                 => 'repo',
  'image-digest'            => 'sha256:1',

  ( map { ( $_ => { Attributes => { QueueArn => 'arn:q', VisibilityTimeout => 360, MessageRetentionPeriod => 86_400 } } ) }
      qw(sqs-queue sqs-dlq)
  ),
  'sqs-queue-redrive'     => { Attributes => { RedrivePolicy => '{"maxReceiveCount":3}' } },
  'sqs-queue-policy'      => { Attributes => { Policy        => '{}' } },
  'lambda-sqs-trigger'    => { State      => 'Enabled', BatchSize => 1 },
  'lambda-sqs-permission' => { Policy     => '{}' },

  ( map { ( $_ => [ { id => 'alrb-mine', events => ['s3:ObjectCreated:*'], filters => [] } ] ) }
      qw(lambda-s3-trigger lambda-s3-sqs-trigger)
  ),
  'lambda-s3-permission' => { Policy => '{}' },
  'ses-rule-set'         => 'default',
  'ses-receipt-rule'     => { Name => 'mine', Recipients => ['a@example.com'] },

  'sns-topic'          => sprintf( $arn, sns => 'news' ),
  'lambda-sns-trigger' => { SubscriptionArn => sprintf( $arn, sns => 'news:4f1c' ) },

  'alb-target-group'  => { TargetGroupArn => 'arn:target-group' },
  'alb-listener-rule' => {
    RuleArn    => 'arn:rule',
    Priority   => '10',
    Conditions => [
      { Field => 'path-pattern', PathPatternConfig => { RegexValues => ['^/api'] } },
      { Field => 'host-header',  HostHeaderConfig  => { Values      => ['app.example.com'] } },
    ],
  },
);

local %ENV = (
  %ENV,
  CACHE_DIR     => $dir,
  REGION        => 'us-east-1',
  FUNCTION_NAME => 'mine',
  RULE_NAME     => 'mine-rule',
  QUEUE_NAME    => 'jobs',
  BUCKET_NAME   => 'files',
  TOPIC_NAME    => 'news',
  LISTENER_ARN  => 'arn:listener',
);

delete @ENV{qw(DLQ_NAME EXPIRE_DAYS KEY_PREFIX RULE_PRIORITY SCHEDULE_EXPRESSION SES_RECIPIENTS)};

# there is no lambda.env here
my $cwd = Cwd::getcwd;
chdir $dir;

$Local::Events::RULE = { Arn => 'arn:rule', ScheduleExpression => 'rate(1 hour)', State => 'ENABLED' };

########################################################################
subtest 'every trigger' => sub {
########################################################################
  my $policies = decode_json( read_file("$share/policies.json") );

  foreach my $type ( sort keys %{ $policies->{trigger_type_map} } ) {
    local $ENV{TRIGGER_TYPE} = $type;

    like( show(), qr/^\s\sTrigger:\s+$type\n.*^\w+[ ]->[ ]\w+$/xsm, $type );
    is( show(1)->{type}, $type, "$type: --json" );
  }

  done_testing;
};

########################################################################
subtest 'eventbridge' => sub {
########################################################################
  local $ENV{TRIGGER_TYPE} = 'eventbridge';

  my $output = show();
  like( $output, qr/Rule:\s+mine-rule\n\s+Schedule:\s+rate[(]1\shour[)]\n\s+State:\s+ENABLED$/xsm, 'enabled' );
  unlike( $output, qr/To\senable/xsm, 'nothing to do' );

  local $Local::Events::RULE = { %{$Local::Events::RULE}, State => 'DISABLED' };
  like(
    show(),
    qr/State:\s+DISABLED\n\s+To\senable\sit:\salr-builder\srun\senable-eventbridge-rule$/xsm,
    'disabled since the build'
  );

  local $ENV{SCHEDULE_EXPRESSION} = 'rate(2 hours)';
  local $Local::Events::ERROR = "ERROR(400): ResourceNotFoundException: Rule mine-rule does not exist\n";
  like( show(), qr/State:\s+DELETED$/xsm, 'deleted' );

  local $Local::Events::ERROR = "AccessDeniedException at x.pl line 3.\n";
  like(
    show(),
    qr/Schedule:\s+rate[(]2\shours[)]\n\s+State:\s+not\schecked:\sAccessDeniedException$/xsm,
    'not allowed to look'
  );
  is( show(1)->{rule}->{error}, 'AccessDeniedException', '--json has the reason' );

  done_testing;
};

########################################################################
subtest 'sns' => sub {
########################################################################
  local $ENV{TRIGGER_TYPE} = 'sns';

  my $output = show();
  like( $output, qr/Topic:\s+news\n\s+Topic\sARN:\s+arn:\S+:news\n\s+Subscription:\s+arn:\S+:news:4f1c$/xsm, 'topic' );
  like( $output, qr/Remaining\safter\sa\steardown\n\n\s+Topic\s+news$/xsm, 'the topic remains' );

  done_testing;
};

########################################################################
subtest 'alb' => sub {
########################################################################
  local $ENV{TRIGGER_TYPE} = 'alb';

  my $output = show();
  like( $output, qr/Path:\s+\^\/api\n\s+Host:\s+app[.]example[.]com\n\s+Priority:\s+10$/xsm,                  'rule' );
  like( $output, qr/Listener:\s+arn:listener\n\s+Rule:\s+arn:rule\n\s+Target\sgroup:\s+arn:target-group$/xsm, 'ARNs' );

  save( 'alb-listener-rule' => { RuleArn => 'arn:rule', Conditions => [] } );
  like( show(), qr/Path:\s+any\n\s+Host:\s+any\n\s+Priority:\s+-$/xsm, 'nothing to match' );

  done_testing;
};

########################################################################
subtest 'trigger.host' => sub {
########################################################################
  save( 'lambda.yml' => <<'END_YAML' );
image:
  handler: MyHandler
trigger:
  type: alb
  listener_arn: arn:aws:elasticloadbalancing:us-east-1:123456789012:listener/app/a/b/c
  host: app.example.com
END_YAML

  my $builder = bless {}, 'Local::Builder';
  $builder->_generate_lambda_env;

  like( read_file("$dir/lambda.env"), qr/^ALB_HOST\s+=\sapp[.]example[.]com$/xsm, 'can be set in lambda.yml' );

  done_testing;
};

chdir $cwd;

done_testing;

1;
