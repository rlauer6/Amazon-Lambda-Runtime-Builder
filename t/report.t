use strict;
use warnings;

use Amazon::Lambda::Runtime::Builder;
use Amazon::Lambda::Runtime::Builder::Helper;
use Cwd qw(getcwd);
use English qw(-no_match_vars);
use File::Temp qw(tempdir);
use File::Which qw(which);
use Test::More;

########################################################################
package Local::Error;
########################################################################

sub new { my ( $class, %args ) = @_; return bless {%args}, $class; }
sub get_error    { return $_[0]->{error}; }
sub get_response { return $_[0]->{response}; }

########################################################################
package Local::Builder;
########################################################################

use parent -norequire, qw(Amazon::Lambda::Runtime::Builder);

sub get_args  { return; }
sub get_color { return; }
sub get_create_bucket { return; }
sub _s3 { return bless {}, 'Local::S3'; }

########################################################################
package Local::S3;
########################################################################

sub list_objects_v2 { return { objects => [ map { { key => $_, size => 10, last_modified => '2026-12-27T00:00:00.000Z' } } 1 .. 2 ] }; }
sub get_bucket_lifecycle_configuration { return; }

########################################################################
package main;
########################################################################

########################################################################
subtest 'not found or failed' => sub {
########################################################################
  my $helper = bless {}, 'Amazon::Lambda::Runtime::Builder::Helper';

  my @not_found = (
    { error => '404' },
    { error => '400', response => { Error  => { Code => 'NoSuchEntity' } } },
    { error => '400', response => { Error  => { Code => 'TargetGroupNotFound', Message => 'gone' } } },
    { error => '400', response => { __type => 'com.amazonaws.sqs#QueueDoesNotExist' } },
    { error => '400', response => { message => 'The function does not exist' } },
  );

  foreach my $err (@not_found) {
    ok( $helper->_is_not_found( Local::Error->new( %{$err} ) ), 'not found' );
  }

  ok( $helper->_is_not_found("remove_x failed: HTTP 404 Not Found - NoSuchBucket: gone\n"), 'S3 not found' );

  my @failed = (
    { error => '403', response => { Error => { Code => 'AccessDenied', Message => 'not authorized' } } },
    { error => '409', response => { Error => { Code => 'DeleteConflict', Message => 'must delete policies first' } } },
    { error => '500', response => 'text' },
    { error => undef, response => undef },
  );

  foreach my $err (@failed) {
    ok( !$helper->_is_not_found( Local::Error->new( %{$err} ) ), 'failed' );
  }

  ok( !$helper->_is_not_found("x failed: HTTP 403 Forbidden - AccessDenied\n"), 'S3 failed' );
  ok( !$helper->_is_not_found(undef), 'no error' );

  done_testing;
};

########################################################################
subtest 'pipeline' => sub {
########################################################################
  plan skip_all => 'GNU make required'
    if !which('make');

  my $dir = tempdir( CLEANUP => 1 );
  my $cwd = getcwd();

  chdir $dir
    or die $OS_ERROR;

  open my $fh, '>', 'Makefile.builder'
    or die $OS_ERROR;

  # Each line is a step, sent the way that alr-helper sends them
  print {$fh} <<'END_MAKEFILE';
SHELL := /bin/bash
lambda-pipeline lambda-teardown:
	@for s in $(STEPS); do echo "target=t step=$${s%:*} status=$${s#*:}" >&$(ALR_STATUS_FD); done
	@echo "target=t step=done status=ok" >&$(ALR_STATUS_FD); $(FAIL)
END_MAKEFILE

  close $fh;

  local %ENV = ( %ENV, FUNCTION_NAME => 'example', TRIGGER_TYPE => 's3-direct', BUCKET_NAME => 'files' );
  delete @ENV{qw(CACHE_DIR EXPIRE_DAYS KEY_PREFIX)};

  my $builder = bless {}, 'Local::Builder';

  my $run = sub {
    my ( $method, $steps, $fail ) = @_;

    local @ENV{qw(STEPS FAIL)} = ( $steps, $fail // 'true' );

    my $output = q{};

    open my $stdout, '>&', \*STDOUT or die $OS_ERROR;
    open my $stderr, '>&', \*STDERR or die $OS_ERROR;
    open STDOUT, '>', "$dir/output" or die $OS_ERROR;
    open STDERR, '>', '/dev/null'   or die $OS_ERROR;

    my $rc = $builder->$method;

    open STDOUT, '>&', $stdout or die $OS_ERROR;
    open STDERR, '>&', $stderr or die $OS_ERROR;

    open my $in, '<', "$dir/output" or die $OS_ERROR;
    $output = do { local $RS = undef; <$in> };

    return ( $rc, $output );
  };

  my ( $rc, $output ) = $run->( 'cmd_teardown_lambda', 'delete-function:ok delete-role:not-found' );
  is( $rc, 0, 'clean teardown' );
  like( $output, qr/lambda-teardown\scomplete/xsm, 'complete' );
  like( $output, qr/^Resources\sRemaining\n\n\s+Bucket\s+files\n\s+2\sfiles\sin\sthe\sbucket/xsm, 'shows what remains' );

  ( $rc, $output ) = $run->( 'cmd_teardown_lambda', 'delete-function:ok detach-all-policies:fail delete-role:fail' );
  isnt( $rc, 0, 'teardown with failures is an error' );
  like( $output, qr/finished\swith\s2\sfailures:\sdetach-all-policies,\sdelete-role$/xsm, 'failures listed' );
  unlike( $output, qr/lambda-teardown\scomplete/xsm, 'not called complete' );
  like( $output, qr/^Resources\sRemaining$/xsm, 'still shows what remains' );

  ( $rc, $output ) = $run->( 'cmd_build_lambda', 'get-function:fail create-function:ok' );
  is( $rc, 0, 'a build may recover from a failed step' );

  ( $rc, $output ) = $run->( 'cmd_build_lambda', 'x:ok', 'exit 1' );
  isnt( $rc, 0, 'failed build' );

  ( $rc, $output ) = $run->( 'cmd_build_lambda', 'x:ok', 'kill -9 $$PPID' );
  isnt( $rc, 0, 'killed build' );

  chdir $cwd
    or die $OS_ERROR;

  done_testing;
};

done_testing;

1;
