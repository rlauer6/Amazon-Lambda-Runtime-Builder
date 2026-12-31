use strict;
use warnings;

use Amazon::Lambda::Runtime::Builder;
use Amazon::Lambda::Runtime::Builder::Helper;
use Amazon::S3::Lite 1.5.0;
use Cwd qw(abs_path);
use English qw(-no_match_vars);
use File::Basename qw(dirname);
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use File::Which qw(which);
use Test::More;

########################################################################
package Local::Helper;
########################################################################

use parent -norequire, qw(Amazon::Lambda::Runtime::Builder::Helper);

sub get_args         { return @{ $_[0]->{args} }; }
sub get_region       { return 'us-east-1'; }
sub get_report_step  { return $_[0]->{report_step}; }
sub command          { return 'test-command'; }
sub cmd_report_step  { $_[0]->{reported} = $_[3]; return 0; }
sub _s3              { return $_[0]->{s3}; }
sub _sts_get_account { return '123456789012'; }

sub _lambda_get_function {
  return { Configuration => { FunctionArn => "arn:aws:lambda:us-east-1:123456789012:function:$_[1]" } };
}

########################################################################
package main;
########################################################################

my $share = abs_path( dirname(__FILE__) . '/../share' );
my $dir   = tempdir( CLEANUP => 1 );
my $xmlns = 'xmlns="http://s3.amazonaws.com/doc/2006-03-01/"';

my $s3 = Amazon::S3::Lite->new( region => 'us-east-1', aws_access_key_id => 'test', aws_secret_access_key => 'test' );

# A bucket that behaves like S3: a PUT replaces everything, and it is
# refused if two notifications have the same prefix.
my ( $stored, $error );

########################################################################
sub request {
########################################################################
  my ( $self, $method, $url, $headers, $body ) = @_;

  return { status => 200, reason => 'OK', content => $stored }
    if $method eq 'GET';

  my %prefixes;

  foreach my $entry ( $body =~ /<Id>(.*?)<\/\w+Configuration>/xsmg ) {
    $prefixes{ $entry =~ /<Value>(.*?)<\/Value>/xsm ? $1 : q{} }++;
  }

  my $message = $error // ( ( grep { $_ > 1 } values %prefixes ) ? 'Configurations overlap.' : undef );

  return {
    status  => 400,
    reason  => 'Bad Request',
    content => qq{<?xml version="1.0"?><Error><Code>InvalidArgument</Code><Message>$message</Message></Error>},
    }
    if $message;

  $stored = $body;

  return { status => 200, reason => 'OK' };
}

no warnings 'redefine';
local *Amazon::S3::Lite::_request = \&request;

########################################################################
sub entry {
########################################################################
  my ( $id, $arn, $prefix ) = @_;

  my ( $type, $target ) = $arn =~ /:sqs:/xsm ? qw(Queue Queue) : qw(CloudFunction CloudFunction);

  return "<${type}Configuration><Id>$id</Id><$target>$arn</$target><Event>s3:ObjectCreated:*</Event>"
    . "<Filter><S3Key><FilterRule><Name>Prefix</Name><Value>$prefix</Value></FilterRule></S3Key></Filter></${type}Configuration>";
}

########################################################################
sub bucket { return $stored = "<NotificationConfiguration $xmlns>@_</NotificationConfiguration>"; }
########################################################################

########################################################################
sub ids {
########################################################################
  return join q{ }, map { $_->{id} } @{ $s3->get_bucket_notification_configuration('files') };
}

########################################################################
sub run {
########################################################################
  my ( $command, $report_step, @args ) = @_;

  my $helper = bless { s3 => $s3, args => [ 'files', @args ], report_step => $report_step }, 'Local::Helper';
  my $method = "cmd_s3_${command}_bucket_notification_configuration";

  open my $stdout, '>&', \*STDOUT      or die $OS_ERROR;
  open my $stderr, '>&', \*STDERR      or die $OS_ERROR;
  open STDOUT,     '>',  '/dev/null'   or die $OS_ERROR;
  open STDERR,     '>',  "$dir/stderr" or die $OS_ERROR;

  my $status = eval { $helper->$method; };
  my $died   = $EVAL_ERROR;

  open STDOUT, '>&', $stdout or die $OS_ERROR;
  open STDERR, '>&', $stderr or die $OS_ERROR;

  open my $fh, '<', "$dir/stderr" or die $OS_ERROR;
  my $output = do { local $RS = undef; <$fh> };

  return ( $status, $died . ( $output // q{} ), $helper->{reported} );
}

my $function = 'arn:aws:lambda:us-east-1:123456789012:function';
my $queue    = 'arn:aws:sqs:us-east-1:123456789012';
my @put      = qw(id:alrb-mine lambda:mine event:s3:ObjectCreated:*);

########################################################################
subtest 'put' => sub {
########################################################################
  bucket( entry( 'other', "$function:other", 'other/' ), '<EventBridgeConfiguration/>' );

  my ( $status, $output ) = run( 'put', 'x', @put, 'name:prefix,value:in, box/' );
  is( $status, 0,                 'put' ) or diag($output);
  is( ids(),   'other alrb-mine', 'added' );
  like( $stored, qr/<EventBridgeConfiguration/xsm,  'EventBridge is kept' );
  like( $stored, qr/<Value>in,\sbox\/<\/Value>/xsm, 'a prefix with a comma' );

  run( 'put', 'x', @put, 'name:prefix,value:new/' );
  is( ids(), 'other alrb-mine', 'replaced' );
  like( $stored, qr/<Value>new\/<\/Value>/xsm, 'changed' );

  bucket();
  ( $status, $output ) = run( 'put', 'x', qw(id:alrb-mine sqs:jobs event:s3:ObjectCreated:*), 'name:prefix,value:' );
  is( $status, 0, 'no prefix' ) or diag($output);
  like( $stored, qr/<Queue>$queue:jobs<\/Queue>/xsm, 'queue' );
  unlike( $stored, qr/<Filter>/xsm, 'no filter' );

  foreach my $args ( [], [qw(lambda:mine event:x)], [qw(id:a event:x)], [ @put, 'name:prefix' ] ) {
    ( $status, $output ) = run( 'put', 'x', @{$args} );
    like( $output, qr/usage|must\sbe/xsm, "rejected: @{$args}" );
  }

  done_testing;
};

########################################################################
subtest 'made by an older version' => sub {
########################################################################
  foreach my $target ( [ 'lambda:mine', "$function:mine" ], [ 'sqs:jobs', "$queue:jobs" ] ) {
    my ( $name, $arn ) = @{$target};

    bucket( entry( 'notification-1', $arn, 'in/' ) );
    my ( $status, $output ) = run( 'put', 'x', 'id:alrb-mine', $name, 'event:s3:ObjectCreated:*', 'name:prefix,value:in/' );
    is( $status, 0,           "$name: build" ) or diag($output);
    is( ids(),   'alrb-mine', 'takes its place' );

    bucket( entry( 'notification-1', $arn, 'in/' ), entry( 'other', "$function:other", 'other/' ) );
    run( 'remove', 'x', 'alrb-mine', $name );
    is( ids(), 'other', "$name: teardown without a new build" );

    bucket( entry( 'notification-1', "$arn-2", 'theirs/' ) );
    run( 'put', 'x', 'id:alrb-mine', $name, 'event:s3:ObjectCreated:*', 'name:prefix,value:in/' );
    run( 'remove', 'x', 'alrb-mine', $name );
    is( ids(), 'notification-1', "$name: someone else's is kept" );
  }

  done_testing;
};

########################################################################
subtest 'AWS refuses' => sub {
########################################################################
  my $before = bucket( entry( 'other', "$function:other", 'in/' ) );

  my ( $status, $output ) = run( 'put', undef, @put, 'name:prefix,value:in/' );
  isnt( $status, 0, 'overlap' );
  is( $stored, $before, 'nothing is changed' );
  like(
    $output,
    qr/Configurations\soverlap.*trigger[.]prefix.*\s\sother\n.*prefix:\s+in\/\n.*target:\s\Q$function\E:other\n/xsm,
    'shows the other one'
  );
  like( $output, qr/alr-helper\sremove-bucket-notification\sfiles\sID/xsm, 'and how to remove it' );

  $error = 'Unable to validate the following destination configurations';
  ( $status, $output ) = run( 'put', undef, @put, 'name:prefix,value:mine/' );
  isnt( $status, 0, 'missing target' );
  like( $output, qr/something\syou\sdeleted.*\s\sother\n/xsm, 'explained' );

  $error = 'Access Denied';
  ( $status, $output ) = run( 'put', undef, @put, 'name:prefix,value:mine/' );
  isnt( $status, 0, 'anything else' );
  unlike( $output, qr/Other\snotifications/xsm, 'is shown as it is' );

  ( $status, $output ) = run( 'remove', undef, 'other' );
  isnt( $status, 0, 'remove' );
  like( $output, qr/Access\sDenied/xsm, 'fails with the reason' );
  $error = undef;

  done_testing;
};

########################################################################
subtest 'remove' => sub {
########################################################################
  bucket( entry( 'other', "$function:other", 'other/' ), entry( 'alrb-mine', "$function:mine", 'in/' ) );

  my ( $status, $output, $reported ) = run( 'remove', 'x', qw(alrb-mine lambda:mine) );
  is( $status, 0,       'remove' ) or diag($output);
  is( ids(),   'other', 'the other one is kept' );

  ( $status, $output, $reported ) = run( 'remove', 'x', qw(alrb-mine lambda:mine) );
  is( $status,   0,           'already removed: not a failure' );
  is( $reported, 'not-found', 'reported' );

  ( $status, $output ) = run( 'remove', undef, 'typo' );
  isnt( $status, 0, 'by hand' );
  like( $output, qr/files\shas\sno\snotification\swith\sthe\sid\stypo/xsm, 'says so' );

  ($status) = run( 'remove', undef );
  is( $status, 0,   'no id' );
  is( ids(),   q{}, 'removes all of them' );

  done_testing;
};

########################################################################
subtest 'show-deployment' => sub {
########################################################################
  local $ENV{FUNCTION_NAME} = 'mine';

  my $find = \&Amazon::Lambda::Runtime::Builder::_our_notification;

  is( $find->( [ { id => 'other' }, { id => 'alrb-mine' } ] )->{id}, 'alrb-mine',      'ours' );
  is( $find->( [ { id => 'notification-1' } ] )->{id},               'notification-1', 'made by an older version' );

  done_testing;
};

########################################################################
subtest 'make' => sub {
########################################################################
  plan skip_all => 'GNU make required'
    if !which('make');

  make_path("$dir/make");

  foreach my $name (qw(Makefile lambda.env cpanfile policies example.tar.gz)) {
    open my $fh, '>', "$dir/make/$name" or die "$name: $OS_ERROR";
    print {$fh} $name eq 'Makefile' ? "include $share/Makefile.mk\n" : q{};
    close $fh;
  }

  my %targets = ( 's3-direct' => 'lambda:example', 'ses-s3' => 'lambda:example', 's3-sqs' => 'sqs:jobs' );

  foreach my $type ( sort keys %targets ) {
    my %output;

    foreach my $target (qw(lambda-pipeline lambda-teardown)) {
      open my $fh, '-|', 'make', '-n', '-C', "$dir/make", "FRAMEWORK_DIR=$share", "TRIGGER_TYPE=$type", 'HANDLER_CLASS=Example',
        'FUNCTION_NAME=example', "DIST_TARBALL=$dir/make/example.tar.gz", 'AWS_ACCOUNT=1', 'BUCKET_NAME=files',
        'QUEUE_NAME=jobs', 'SES_RECIPIENTS=a@example.com', $target
        or die "make: $OS_ERROR";

      $output{$target} = join q{}, <$fh>;
      ok( close $fh, "$type $target" );
    }

    like(
      $output{'lambda-pipeline'},
      qr/put-bucket-notification\s[\\\s]*files\s[\\\s]*id:alrb-example\s[\\\s]*$targets{$type}\s/xsm,
      'puts our own'
    );
    like(
      $output{'lambda-teardown'},
      qr/remove-bucket-notification\sfiles\salrb-example\s$targets{$type}\s/xsm,
      'removes our own'
    );
  }

  done_testing;
};

done_testing;

1;
