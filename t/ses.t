use strict;
use warnings;

use Amazon::Lambda::Runtime::Builder::Helper;
use English qw(-no_match_vars);
use Test::More;

########################################################################
package Local::SES;
########################################################################

sub DescribeActiveReceiptRuleSet {
  my ($self) = @_;

  ++$self->{describes};

  my $err = shift @{ $self->{errors} // [] };

  die $err
    if $err;

  return $self->{active};
}

sub CreateReceiptRule { return $_[0]->_record( create => $_[1] ); }
sub UpdateReceiptRule { return $_[0]->_record( update => $_[1] ); }
sub DeleteReceiptRule { return $_[0]->_record( delete => $_[1] ); }

sub CreateReceiptRuleSet    { return $_[0]->_record( create_set   => $_[1] ); }
sub SetActiveReceiptRuleSet { return $_[0]->_record( activate_set => $_[1] ); }

sub _record {
  my ( $self, $name, $request ) = @_;

  $self->{$name} = $request;

  return {};
}

########################################################################
package Local::Error;
########################################################################

sub new { return bless { response => { Error => { Code => $_[1] } } }, $_[0]; }
sub get_response { return $_[0]->{response}; }

########################################################################
package Local::S3;
########################################################################

sub get_bucket_policy { return $_[0]->{policy}; }

sub put_bucket_policy {
  my ( $self, $bucket, $policy ) = @_;

  @{$self}{qw(bucket policy)} = ( $bucket, $policy );

  return 1;
}

########################################################################
package Local::Helper;
########################################################################

use parent -norequire, qw(Amazon::Lambda::Runtime::Builder::Helper);
use English qw(-no_match_vars);

sub get_args         { return @{ $_[0]->{args} }; }
sub get_region       { return 'us-east-1'; }
sub get_report_step  { return $_[0]->{report_step}; }
sub command          { return 'test-command'; }
sub cmd_report_step  { return $_[0]->{reported} = $_[3]; }
sub _ses             { return $_[0]->{ses}; }
sub _s3              { return $_[0]->{s3}; }
sub _sts_get_account { return '123456789012'; }
sub _ses_wait        { return ++$_[0]->{waits}; }

sub _handle_response {
  my ( $self, $response ) = @_;

  die $EVAL_ERROR
    if $EVAL_ERROR;

  return $response;
}

########################################################################
package main;
########################################################################

my $BUCKET = 'help-mail';
my $RULE   = 'mail-forwarder';

########################################################################
sub helper {
########################################################################
  my (@rules) = @_;

  return bless {
    ses => bless( { active => { Metadata => { Name => 'inbound' }, Rules => [@rules] } }, 'Local::SES' ),
    s3  => bless( {}, 'Local::S3' ),
  }, 'Local::Helper';
}

########################################################################
sub rule {
########################################################################
  my ( $name, @actions ) = @_;

  return { Name => $name, Actions => \@actions };
}

########################################################################
sub run {
########################################################################
  my ( $helper, $method, @args ) = @_;

  $helper->{args} = \@args;

  return $helper->$method;
}

my $save  = { S3Action     => { BucketName  => $BUCKET } };
my $other = { S3Action     => { BucketName  => 'other-mail' } };
my $call  = { LambdaAction => { FunctionArn => 'arn:aws:lambda:us-east-1:123456789012:function:old' } };

########################################################################
subtest 'active rule set' => sub {
########################################################################
  my $helper = helper();
  is( run( $helper, 'cmd_ses_get_active_rule_set' ), 'inbound', 'name of the active rule set' );

  foreach my $none ( {}, undef, q{} ) {
    $helper->{ses}->{active} = $none;
    is( run( $helper, 'cmd_ses_get_active_rule_set' ), q{}, 'no active rule set is not an error' );
  }

  eval { run( $helper, 'cmd_ses_create_receipt_rule', $RULE, $BUCKET, 'recipients:help@example.com' ); };
  like( $EVAL_ERROR, qr/no active SES receipt rule set in us-east-1/, 'cannot create a rule without one' );
  ok( !$helper->{ses}->{create}, 'nothing created' );

  done_testing;
};

########################################################################
subtest 'throttling' => sub {
########################################################################
  my $helper = helper();
  $helper->{ses}->{errors} = [ map { Local::Error->new('Throttling') } 1 .. 2 ];
  is( run( $helper, 'cmd_ses_get_active_rule_set' ), 'inbound', 'throttled call is tried again' );
  is( $helper->{waits}, 2, 'waits between attempts' );

  $helper = helper();
  $helper->{ses}->{errors} = [ map { Local::Error->new('Throttling') } 1 .. 9 ];
  eval { run( $helper, 'cmd_ses_get_active_rule_set' ); };
  ok( $EVAL_ERROR, 'gives up' );
  is( $helper->{ses}->{describes}, 5, 'after 5 attempts' );

  foreach my $err ( Local::Error->new('AccessDenied'), "some other error\n" ) {
    $helper = helper();
    $helper->{ses}->{errors} = [$err];
    eval { run( $helper, 'cmd_ses_get_active_rule_set' ); };
    is( $EVAL_ERROR, $err, 'other errors are passed on' );
    is( $helper->{ses}->{describes}, 1, 'and not tried again' );
  }

  done_testing;
};

########################################################################
subtest 'create a rule set' => sub {
########################################################################
  my $helper = helper();
  eval { run( $helper, 'cmd_ses_create_rule_set', 'mine' ); };
  like( $EVAL_ERROR, qr/inbound is already active/, 'an active rule set is not replaced' );
  ok( !$helper->{ses}->{create_set} && !$helper->{ses}->{activate_set}, 'nothing changed' );

  $helper->{ses}->{active} = {};
  run( $helper, 'cmd_ses_create_rule_set', 'mine' );
  is_deeply( $helper->{ses}->{create_set},   { RuleSetName => 'mine' }, 'created' );
  is_deeply( $helper->{ses}->{activate_set}, { RuleSetName => 'mine' }, 'made active' );

  done_testing;
};

########################################################################
subtest 'create a rule' => sub {
########################################################################
  my $helper = helper( rule( 'first', $other ), rule( 'last', $other, $call ) );

  run( $helper, 'cmd_ses_create_receipt_rule', $RULE, $BUCKET, 'recipients:help@example.com, info@example.com', 'prefix:incoming/' );

  is_deeply(
    $helper->{ses}->{create},
    { RuleSetName => 'inbound',
      After       => 'last',
      Rule        => {
        Name        => $RULE,
        Enabled     => 'true',
        ScanEnabled => 'true',
        TlsPolicy   => 'Optional',
        Recipients  => [qw(help@example.com info@example.com)],
        Actions     => [ { S3Action => { BucketName => $BUCKET, ObjectKeyPrefix => 'incoming/' } } ],
      },
    },
    'added after the existing rules'
  );

  $helper = helper();
  run( $helper, 'cmd_ses_create_receipt_rule', $RULE, $BUCKET, 'recipients:help@example.com' );
  ok( !exists $helper->{ses}->{create}->{After}, 'no After in an empty rule set' );
  ok( !exists $helper->{ses}->{create}->{Rule}->{Actions}->[0]->{S3Action}->{ObjectKeyPrefix}, 'prefix is optional' );

  # a rule without recipients would match all mail
  foreach my $args ( [], ['prefix:incoming/'], ['recipients:'], ['recipients:,'], ['recipient:help@example.com'] ) {
    $helper = helper();
    eval { run( $helper, 'cmd_ses_create_receipt_rule', $RULE, $BUCKET, @{$args} ); };
    ok( $EVAL_ERROR && !$helper->{ses}->{create}, sprintf 'rejected: %s', $args->[0] // 'no recipients' );
  }

  done_testing;
};

########################################################################
subtest 'update a rule' => sub {
########################################################################
  my $helper = helper( rule( $RULE, $save ) );
  run( $helper, 'cmd_ses_create_receipt_rule', $RULE, $BUCKET, 'recipients:new@example.com' );
  is_deeply( $helper->{ses}->{update}->{Rule}->{Recipients}, ['new@example.com'], 'our rule is updated' );
  ok( !$helper->{ses}->{create},                   'not created again' );
  ok( !exists $helper->{ses}->{update}->{After}, 'After is not valid for an update' );

  foreach my $rule ( rule( $RULE, $other ), rule( $RULE, $save, $call ), rule( $RULE, $call ), rule($RULE) ) {
    $helper = helper($rule);
    eval { run( $helper, 'cmd_ses_create_receipt_rule', $RULE, $BUCKET, 'recipients:help@example.com' ); };
    like( $EVAL_ERROR, qr/not changing it/, 'a rule that does something else is refused' );
    ok( !$helper->{ses}->{update}, 'and is not changed' );
  }

  done_testing;
};

########################################################################
subtest 'delete a rule' => sub {
########################################################################
  my $helper = helper( rule( $RULE, $save ) );
  run( $helper, 'cmd_ses_delete_receipt_rule', $RULE, $BUCKET );
  is_deeply( $helper->{ses}->{delete}, { RuleSetName => 'inbound', RuleName => $RULE }, 'our rule is deleted' );

  $helper = helper( rule( $RULE, $save, $call ) );
  eval { run( $helper, 'cmd_ses_delete_receipt_rule', $RULE, $BUCKET ); };
  like( $EVAL_ERROR, qr/not deleting it/, 'a rule that does something else is refused' );
  ok( !$helper->{ses}->{delete}, 'and is not deleted' );

  $helper = helper();
  $helper->{report_step} = 'teardown';
  run( $helper, 'cmd_ses_delete_receipt_rule', $RULE, $BUCKET );
  is( $helper->{reported}, 'not-found', 'a missing rule is reported, not an error' );
  ok( !$helper->{ses}->{delete}, 'and SES is not called' );

  done_testing;
};

########################################################################
subtest 'bucket policy' => sub {
########################################################################
  my $helper = helper();
  run( $helper, 'cmd_s3_set_bucket_ses_policy', $BUCKET, $RULE, 'incoming/' );

  my $statement = {
    Sid       => 'AllowSES-mail-forwarder',
    Effect    => 'Allow',
    Principal => { Service => 'ses.amazonaws.com' },
    Action    => 's3:PutObject',
    Resource  => 'arn:aws:s3:::help-mail/incoming/*',
    Condition => {
      StringEquals => {
        'aws:SourceAccount' => '123456789012',
        'aws:SourceArn'     => 'arn:aws:ses:us-east-1:123456789012:receipt-rule-set/inbound:receipt-rule/mail-forwarder',
      },
    },
  };

  is( $helper->{s3}->{bucket}, $BUCKET, 'right bucket' );
  is_deeply( $helper->{s3}->{policy}, { Version => '2012-10-17', Statement => [$statement] }, 'new policy' );

  my $theirs = { Sid => 'Theirs', Effect => 'Deny' };

  # a lone statement, then a list that already has an old copy of ours
  foreach my $existing ( $theirs, [ { %{$statement}, Resource => 'old' }, $theirs ] ) {
    $helper->{s3}->{policy} = { Version => '2012-10-17', Id => 'keep', Statement => $existing };
    run( $helper, 'cmd_s3_set_bucket_ses_policy', $BUCKET, $RULE, 'incoming/' );
    is_deeply(
      $helper->{s3}->{policy},
      { Version => '2012-10-17', Id => 'keep', Statement => [ $theirs, $statement ] },
      'other statements are kept'
    );
  }

  run( $helper, 'cmd_s3_set_bucket_ses_policy', $BUCKET, $RULE );
  is( $helper->{s3}->{policy}->{Statement}->[1]->{Resource}, 'arn:aws:s3:::help-mail/*', 'prefix is optional' );

  done_testing;
};

done_testing;
