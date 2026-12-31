use strict;
use warnings;

use Amazon::API::Error;
use Amazon::Lambda::Runtime::Builder::Helper;
use Cwd qw(abs_path);
use English qw(-no_match_vars);
use File::Basename qw(dirname);
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use File::Which qw(which);
use Test::More;

########################################################################
package Local::Lambda;
########################################################################

sub AddPermission { return $_[0]->{request} = $_[1]; }

########################################################################
package Local::Helper;
########################################################################

use parent -norequire, qw(Amazon::Lambda::Runtime::Builder::Helper);

sub get_args         { return @{ $_[0]->{args} }; }
sub _lambda          { return $_[0]->{lambda}; }
sub _sts_get_account { return '123456789012'; }
sub _handle_response { return 0; }

########################################################################
package main;
########################################################################

# Use the distribution under test, never an older installed share directory.
my $share = abs_path( dirname(__FILE__) . '/../share' );
my $dir   = tempdir( CLEANUP => 1 );
my $cache = "$dir/.cache/example";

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
sub add_permission {
########################################################################
  my (@args) = @_;

  my $lambda = bless {}, 'Local::Lambda';
  my $helper = bless { args => \@args, lambda => $lambda }, 'Local::Helper';

  eval { return $helper->cmd_lambda_add_permission; };

  return $lambda->{request};
}

########################################################################
sub run_make {
########################################################################
  my (@args) = @_;

  unlink "$dir/calls";

  my $command = join q{ }, 'make', '-s', '-C', $dir, "FRAMEWORK_DIR=$share", "DIST_TARBALL=$dir/example.tar.gz",
    qw(HANDLER_CLASS=Example FUNCTION_NAME=example AWS_ACCOUNT=1), '-o', "$cache/lambda-function", @args, '2>&1';

  my $output = qx{$command};

  return ( $CHILD_ERROR >> 8, $output, slurp_file("$dir/calls") );
}

########################################################################
subtest 'add-permission' => sub {
########################################################################
  my %permission = ( FunctionName => 'f', StatementId => 'id', Action => 'lambda:InvokeFunction' );
  my @args       = qw(f id lambda:InvokeFunction);
  my $arn        = 'arn:aws:sqs:us-east-1:123456789012:queue';

  is_deeply(
    add_permission( @args, 'elasticloadbalancing.amazonaws.com' ),
    { %permission, Principal => 'elasticloadbalancing.amazonaws.com' },
    'no condition'
  );

  is_deeply(
    add_permission( @args, 'sqs.amazonaws.com', $arn ),
    { %permission, Principal => 'sqs.amazonaws.com', SourceArn => $arn },
    'source ARN'
  );

  is_deeply(
    add_permission( @args, 's3.amazonaws.com', 'arn:aws:s3:::bucket' ),
    { %permission, Principal => 's3.amazonaws.com', SourceArn => 'arn:aws:s3:::bucket', SourceAccount => '123456789012' },
    'S3 also has the account'
  );

  my %conditions = (
    'function-url-auth-type:NONE'    => { FunctionUrlAuthType   => 'NONE' },
    'function-url-auth-type=AWS_IAM' => { FunctionUrlAuthType   => 'AWS_IAM' },
    'invoked-via-function-url:true'  => { InvokedViaFunctionUrl => 1 },
    'invoked-via-function-url:false' => { InvokedViaFunctionUrl => 0 },
  );

  foreach my $condition ( sort keys %conditions ) {
    is_deeply( add_permission( @args, q{*}, $condition ),
      { %permission, Principal => q{*}, %{ $conditions{$condition} } }, $condition );
  }

  foreach my $invalid (
    qw(invoked-via-function-ulr:true invoked-via-function-url:yes invoked-via-function-url function-url-auth-type:none queue)) {
    is( add_permission( @args, q{*}, $invalid ), undef, "$invalid: not sent" );
    like( $EVAL_ERROR, qr/\AERROR:\s/xsm, "$invalid: error" );
  }
};

########################################################################
subtest 'the recipes' => sub {
########################################################################
  plan skip_all => 'GNU make required'
    if !which('make');

  my $not_found = Amazon::API::Error->new( { error => 404, api => 'Lambda', action => 'Get', response => {} } );
  like( "$not_found", qr/ERROR[(]404[)]/xsm, 'the recipes can find a 404' );

  make_path( "$dir/bin", $cache );

  # Keeps the URL and the policy in files, like Lambda
  write_file( "$dir/bin/alr-helper", <<'END_OF_SCRIPT' );
#!/bin/bash
[[ "$1" = report-step ]] && exit 0
[[ "$1" = --report-step ]] && shift 2
echo "$*" >> calls
not_found() { echo 'API ERROR(404): Amazon::API::Lambda->X {"message":"it does not exist"}' >&2; exit 1; }
if [[ "$1" = "$DENY" ]]; then echo 'API ERROR(403): not authorized' >&2; exit 1; fi
case "$1" in
  get-function-url-config)    [[ -e url ]] || not_found; cat url ;;
  create-function-url-config) echo '{"FunctionUrl":"https://example.com/","InvokeMode":"'$3'"}' | tee url ;;
  delete-function-url-config) [[ -e url ]] || not_found; rm url ;;
  get-lambda-policy)          [[ -s policy ]] || not_found; cat policy ;;
  add-permission)             echo "$*" >> policy; echo '{}' ;;
  report-output)              cat ;;
  remove-permission)          grep -q " $3 " policy || not_found; sed -i.bak "/ $3 /d" policy ;;
esac
END_OF_SCRIPT

  write_file( "$dir/bin/dnk", <<"END_OF_SCRIPT" );
#!$EXECUTABLE_NAME
use JSON::PP;
my \$json = join q{}, <STDIN>;
print decode_json(\$json)->{ \$ARGV[0] } // q{};
END_OF_SCRIPT

  write_file( "$dir/bin/curl", "#!/bin/bash\necho \"curl \$*\"\n" );

  foreach my $file (qw(alr-helper dnk curl)) {
    chmod 0755, "$dir/bin/$file";
  }

  write_file( "$dir/lambda.env",     q{} );
  write_file( "$dir/example.tar.gz", q{} );
  write_file( "$dir/Makefile",       "include $share/Makefile.mk\n" );

  local $ENV{PATH} = "$dir/bin:$ENV{PATH}";
  delete local @ENV{
    qw(ALR_STATUS_FD CACHE_BUST DIST_NAME DIST_TARBALL INVOKE_MODE LAMBDA_ENV MAKEFLAGS MAKELEVEL MFLAGS MODULE_NAME)};

  my $file = "$cache/lambda-function-url";

  my ( $status, $output, $calls ) = run_make('lambda-function-url');

  is( $status, 0, 'new function' )
    or diag($output);

  is( slurp_file($file), "https://example.com/\n", 'the URL is saved' );
  like( $output, qr/^Function\sURL:\shttps:\/\/example[.]com\/$/xsm,            'and shown' );
  like( $calls,  qr/^create-function-url-config\sexample\sRESPONSE_STREAM$/xsm, 'streaming' );

  my $policy = slurp_file("$dir/policy");

  like(
    $policy,
    qr/\sallow-public-url\slambda:InvokeFunctionUrl\s[*]\sfunction-url-auth-type:NONE$/xsm,
    'permission for the URL'
  );
  like(
    $policy,
    qr/\sallow-public-url-invoke\slambda:InvokeFunction\s[*]\sinvoked-via-function-url:true$/xsm,
    'permission to invoke, only by the URL'
  );

  ( $status, $output ) = run_make('test-streaming');
  like( $output, qr/^curl\s-sN\shttps:\/\/example[.]com\/$/xsm, 'test-streaming' );

  # someone else's .cache, or after make clean
  unlink glob "$cache/lambda-function-url*";
  ( $status, $output, $calls ) = run_make('lambda-function-url');

  is( $status,           0,                        'function that has a URL' );
  is( slurp_file($file), "https://example.com/\n", 'the URL is saved' );
  unlike( $calls, qr/^(?:create|add)-/xsm, 'nothing is changed' );

  ( $status, $output ) = run_make('lambda-function-url-teardown');

  is( $status, 0, 'teardown' )
    or diag($output);

  ok( !-e "$dir/url", 'the URL is deleted' );
  is( slurp_file("$dir/policy"),           q{}, 'so are the permissions' );
  is( scalar @{ [ glob "$cache/*url*" ] }, 0,   'and the sentinels' );

  ($status) = run_make('lambda-function-url-teardown');
  is( $status, 0, 'teardown again' );

  foreach my $deny (qw(get-function-url-config create-function-url-config add-permission)) {
    # a new function
    unlink "$dir/url", "$dir/policy", glob "$cache/lambda-function-url*";

    local $ENV{DENY} = $deny;

    ( $status, $output ) = run_make('lambda-function-url');
    isnt( $status, 0, "$deny fails: so does make" );
    like( $output, qr/ERROR[(]403[)]/xsm, "$deny fails: with the reason" );
    ok( !-e $file, "$deny fails: no URL is saved" );
  }

  run_make('lambda-function-url');

  {
    local $ENV{DENY} = 'delete-function-url-config';

    ( $status, $output ) = run_make('lambda-function-url-teardown');
    isnt( $status, 0, 'the URL is not deleted: make fails' );
    like( $output, qr/ERROR[(]403[)]/xsm, 'with the reason' );
    ok( -e $file, 'and it is not forgotten' );
  }
};

########################################################################
subtest 'builder.mk' => sub {
########################################################################
  my $builder_mk = slurp_file("$share/builder.mk");

  foreach my $target (qw(lambda-function-url lambda-function-url-teardown test-streaming)) {
    like( $builder_mk, qr/^\Q$target\E:\n\t\S+\s-f\s\S+\s\Q$target\E$/xsm, "forwards $target" );
  }
};

done_testing;

1;
