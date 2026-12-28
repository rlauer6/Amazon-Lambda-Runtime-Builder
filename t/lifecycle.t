use strict;
use warnings;

use Amazon::Lambda::Runtime::Builder;
use Amazon::Lambda::Runtime::Builder::Helper;
use Cwd qw(abs_path);
use English qw(-no_match_vars);
use File::Path qw(make_path);
use File::ShareDir qw(dist_dir);
use File::Temp qw(tempdir);
use File::Which qw(which);
use Test::More;

########################################################################
package Local::S3;
########################################################################

sub get_bucket_lifecycle_configuration { return $_[0]->{configuration}; }
sub put_bucket_lifecycle_rule { return $_[0]->{put} = $_[2]; }
sub delete_bucket_lifecycle_rule { return $_[0]->{deleted}; }

########################################################################
package Local::Helper;
########################################################################

use parent -norequire, qw(Amazon::Lambda::Runtime::Builder::Helper);
use English qw(-no_match_vars);

sub get_args        { return @{ $_[0]->{args} }; }
sub get_report_step { return $_[0]->{report_step}; }
sub command         { return 'test-command'; }
sub cmd_report_step { return $_[0]->{reported} = $_[3]; }
sub _s3             { return $_[0]->{s3}; }

sub _handle_response {
  my ( $self, $response ) = @_;

  die $EVAL_ERROR
    if $EVAL_ERROR;

  return $response;
}

########################################################################
package main;
########################################################################

my $dir = tempdir( CLEANUP => 1 );

########################################################################
sub write_file {
########################################################################
  my ( $file, $content ) = @_;

  open my $fh, '>', $file
    or die "$file: $OS_ERROR";

  print {$fh} $content;

  close $fh;

  return;
}

########################################################################
sub run {
########################################################################
  my ( $method, $s3, @args ) = @_;

  my $helper = bless { s3 => bless( $s3, 'Local::S3' ), args => \@args }, 'Local::Helper';

  return $helper->$method;
}

########################################################################
subtest 'commands' => sub {
########################################################################
  my $s3 = {};
  run( 'cmd_s3_put_lifecycle_rule', $s3, qw(bucket example days:30 prefix:incoming/) );
  is_deeply(
    $s3->{put},
    { ID => 'example', Status => 'Enabled', Filter => { Prefix => 'incoming/' }, Expiration => { Days => 30 } },
    'delete files under a prefix'
  );

  run( 'cmd_s3_put_lifecycle_rule', $s3, qw(bucket example days:1 prefix:) );
  is_deeply( $s3->{put}->{Filter}, { Prefix => q{} }, 'empty prefix is the whole bucket' );

  write_file( "$dir/rule.json", '{"ID":"mine","Status":"Enabled","Filter":{},"Transitions":[{"Days":1,"StorageClass":"GLACIER"}]}' );
  run( 'cmd_s3_put_lifecycle_rule', $s3, 'bucket', "file://$dir/rule.json" );
  is( $s3->{put}->{Transitions}->[0]->{StorageClass}, 'GLACIER', 'any rule from a file' );

  # Never guess about deleting files
  foreach my $args ( [], ['days:30'], ['prefix:x'], [ 'days:0', 'prefix:' ], [ 'days:', 'prefix:' ], [ 'days:1.5', 'prefix:' ],
    [ 'days:x', 'prefix:' ], [ 'days:30', 'prefx:' ], [ 'days:30', 'prefix' ] )
  {
    $s3 = {};
    ok( !eval { run( 'cmd_s3_put_lifecycle_rule', $s3, 'bucket', 'example', @{$args} ); 1 } && !$s3->{put}, "rejected: @{$args}" );
  }

  my $configuration = { Rules => [ { ID => 'a' }, { ID => 'b' } ] };
  is_deeply( run( 'cmd_s3_get_lifecycle_rule', { configuration => $configuration }, qw(bucket b) ), { ID => 'b' }, 'get a rule' );
  is_deeply( run( 'cmd_s3_get_lifecycle_rule', { configuration => $configuration }, 'bucket' ), $configuration, 'get all' );
  is( run( 'cmd_s3_get_lifecycle_rule', { configuration => $configuration }, qw(bucket c) ), undef, 'no such rule' );
  is( run( 'cmd_s3_get_lifecycle_rule', {}, qw(bucket c) ), undef, 'no rules' );

  my $helper = bless { s3 => bless( {}, 'Local::S3' ), args => [qw(bucket example)], report_step => 'x' }, 'Local::Helper';
  $helper->cmd_s3_delete_lifecycle_rule;
  is( $helper->{reported}, 'not-found', 'deleting a missing rule is not a failure' );

  done_testing;
};

########################################################################
subtest 'expiration' => sub {
########################################################################
  my $builder = bless {}, 'Amazon::Lambda::Runtime::Builder';

  local @ENV{qw(EXPIRE_DAYS KEY_PREFIX)} = ( 30, 'incoming/' );
  is( $builder->_expiration, 'files under incoming/ are deleted after 30 days', 'prefix' );

  local $ENV{KEY_PREFIX} = q{};
  local $ENV{EXPIRE_DAYS} = 1;
  is( $builder->_expiration, 'ALL files are deleted after 1 day', 'whole bucket' );

  local $ENV{EXPIRE_DAYS} = q{};
  is( scalar $builder->_expiration, undef, 'not set' );

  done_testing;
};

########################################################################
subtest 'make' => sub {
########################################################################
  plan skip_all => 'GNU make required'
    if !which('make');

  my $share = -f 'share/lambda-mapping.yml'
    ? abs_path('share')
    : dist_dir('Amazon-Lambda-Runtime-Builder');

  my $cache = "$dir/.cache/example";
  make_path($cache);

  write_file( "$dir/Makefile", "include $share/Makefile.mk\n" );

  foreach my $name (qw(lambda.env cpanfile policies example.tar.gz)) {
    write_file( "$dir/$name", q{} );
  }

  my $dry_run = sub {
    my ( $type, @args ) = @_;

    open my $fh, '-|', 'make', '-n', '-C', $dir, "FRAMEWORK_DIR=$share", "TRIGGER_TYPE=$type", 'HANDLER_CLASS=Example',
      'FUNCTION_NAME=example', "DIST_TARBALL=$dir/example.tar.gz", 'AWS_ACCOUNT=1', 'BUCKET_NAME=files', @args, 'lambda-pipeline'
      or die "make: $OS_ERROR";

    my @lines = <$fh>;

    close $fh
      or die "make $type failed\n";

    return join q{}, @lines;
  };

  foreach my $type (qw(s3-direct s3-sqs ses-s3)) {
    unlink "$cache/s3-lifecycle-rule";
    unlike( $dry_run->($type), qr/lifecycle-rule/xsm, "$type: not used unless you ask" );

    like(
      $dry_run->( $type, 'EXPIRE_DAYS=30', 'KEY_PREFIX=incoming/' ),
      qr/put-lifecycle-rule[\s\\]+files[\s\\]+example[\s\\]+"days:30"[\s\\]+"prefix:incoming\/"/xsm, "$type: rule added"
    );

    write_file( "$cache/s3-lifecycle-rule", q{} );
    like( $dry_run->($type), qr/delete-lifecycle-rule\sfiles\sexample/xsm, "$type: rule removed with expire_days" );
  }

  unlike( $dry_run->( 'sqs', 'EXPIRE_DAYS=30' ), qr/lifecycle-rule/xsm, 'sqs has no bucket' );

  done_testing;
};

done_testing;

1;
