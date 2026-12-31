use strict;
use warnings;

use Amazon::Lambda::Runtime::Builder;
use Cwd qw(abs_path);
use English qw(-no_match_vars);
use File::Basename qw(dirname);
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use File::Which qw(which);
use IO::Select;
use Test::More;
use Time::HiRes qw(time);

plan skip_all => 'GNU make required'
  if !which('make');

# Use the distribution under test, never an older installed share directory.
my $share = abs_path( dirname(__FILE__) . '/../share' );
my $dir   = tempdir( CLEANUP => 1 );
my $cache = "$dir/.cache/example";
my $lib   = join q{:}, map { abs_path($_) } grep { !ref && -d } @INC;

no warnings qw(redefine once);
*Amazon::Lambda::Runtime::Builder::dist_dir = sub { return $share; };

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
# Each run is a new process, like the command. Returns the exit status, the
# output, and how long it took for the first line of a result to arrive.
########################################################################
sub alr_builder {
########################################################################
  my (@args) = @_;

  my $start = time;
  my $pid   = open my $in, '-|' // die $OS_ERROR;

  if ( !$pid ) {
    chdir $dir;
    open STDERR, '>&', \*STDOUT or die $OS_ERROR;

    local @ARGV = ( '--no-color', @args );
    my $rc = eval { Amazon::Lambda::Runtime::Builder->main; };

    print $EVAL_ERROR ? $EVAL_ERROR : q{};
    STDOUT->flush;
    require POSIX;
    POSIX::_exit( $EVAL_ERROR ? 255 : $rc );
  }

  my ( $output, $first ) = (q{});

  while ( sysread $in, my $chunk, 4096 ) {
    $output .= $chunk;

    if ( !defined $first && $output =~ /one/xsm ) {
      $first = time - $start;
    }
  }

  close $in;

  return ( $CHILD_ERROR >> 8, $output, $first, time - $start );
}

########################################################################
subtest 'alr-builder' => sub {
########################################################################
  make_path( "$dir/bin", $cache );

  # the real one, for what it does here, and a stand-in for AWS
  write_file( "$dir/bin/alr-helper", <<"END_OF_SCRIPT" );
#!/bin/bash
if [[ "\$1" = report-* ]]; then
  PERL5LIB='$lib' exec '$EXECUTABLE_NAME' -MAmazon::Lambda::Runtime::Builder::Helper -e 'exit Amazon::Lambda::Runtime::Builder::Helper->main' -- "\$@"
fi
[[ "\$1" = --report-step ]] && shift 2
echo "\$*" >> calls
case "\$1" in
  invoke-function) [[ -z "\$FAIL" ]] || { echo 'API ERROR(500): sorry' >&2; exit 1; }
                   printf '{"text":"100%% \\xe2\\x98\\xba'; sleep 2; printf '\\\\n"}' ;;
esac
END_OF_SCRIPT

  chmod 0755, "$dir/bin/alr-helper";

  write_file( "$dir/lambda.env",
    "FUNCTION_NAME = example\nHANDLER_CLASS = Example\nTRIGGER_TYPE = sqs\nQUEUE_NAME = q\nAWS_ACCOUNT = 1\n" );
  write_file( "$dir/Example-1.0.0.tar.gz", q{} );
  write_file( "$dir/payload.json",         q{} );
  write_file( "$dir/Makefile.builder",     <<"END_OF_MAKEFILE" );
FRAMEWORK_DIR := $share
include $share/Makefile.mk

slow: ## a line at a time
	\@{ echo one; sleep 2; echo two; } | alr-helper report-output

try-teardown:
	\@alr-helper report-step \$@ start; alr-helper report-step \$@ delete-it fail; alr-helper report-step \$@ done ok
END_OF_MAKEFILE

  local $ENV{PATH} = "$dir/bin:$ENV{PATH}";
  delete local @ENV{
    qw(ALR_STATUS_FD CACHE_DIR DIST_NAME DIST_TARBALL HANDLER_CLASS LAMBDA_ENV LAMBDA_YAML MAKEFLAGS MAKELEVEL MFLAGS
      MODULE_NAME MODULINO_WRAPPER NO_ECHO PAYLOAD)
  };

  write_file( "$cache/lambda-function", q{} );

  my ( $status, $output, $first, $elapsed ) = alr_builder( 'run', 'slow' );

  is( $status, 0, 'run' );
  like( $output, qr/^one\ntwo\nslow\scomplete\sin\s/xsm, 'shows the result, then the summary' );
  cmp_ok( $elapsed - $first, q{>}, 1.5, 'as it arrives' );
  like( slurp_file("$dir/build.log"), qr/^one\ntwo$/xsm, 'and it is in the log' );

  ( $status, $output ) = alr_builder( 'run', 'try-teardown' );
  isnt( $status, 0, 'a teardown that could not delete something' );
  like( $output, qr/try-teardown\sfinished\swith\s1\sfailure:\sdelete-it/xsm, 'says what' );

  ( $status, $output ) = alr_builder( 'run', 'no-such-target' );
  isnt( $status, 0, 'no such target' );
  like( $output, qr/No\srule\sto\smake\starget\s'no-such-target'/xsm, 'says so' );

  foreach my $args ( ['TIMEOUT=30'], [ 'TIMEOUT=30', 'image' ] ) {
    ( $status, $output ) = alr_builder( 'run', @{$args} );
    isnt( $status, 0, "run @{$args}" );
    like( $output, qr/usage:\salr-builder\srun/xsm, 'usage' );
  }

  unlink "$dir/calls";
  ( $status, $output ) = alr_builder('run');
  is( $status, 0, 'run without a target' );
  like( $output, qr/^Usage:\salr-builder\srun\s\[target\]/xsm, 'shows how to use it' );
  like( $output, qr/^\s+update-function\s+\w/xsm,              'and the targets' );
  ok( !-e "$dir/calls", 'and calls nothing' );

  my ($list) = $output =~ /^Targets:\n(.*?)\n\n/xsm;
  my @targets = $list =~ /^\s+([\w-]+)\s/xsmg;
  my %real
    = map { $_ => 1 } map { slurp_file($_) =~ /^([[:lower:]][\w-]*):/xsmg } ( "$dir/Makefile.builder", glob "$share/*.mk" );
  my %seen;

  cmp_ok( scalar @targets, q{>}, 25, 'found the list' );
  is_deeply( [ grep { !$real{$_} || $seen{$_}++ } @targets ], [], 'each can be run, and is there once' );
};

########################################################################
subtest 'invoke' => sub {
########################################################################
  local $ENV{PATH} = "$dir/bin:$ENV{PATH}";
  delete local @ENV{qw(ALR_STATUS_FD MODULE_NAME DIST_NAME MAKEFLAGS MAKELEVEL)};

  # nothing to build
  my $make = which('make');
  write_file( "$dir/bin/make", qq{#!/bin/bash\nexec '$make' -o "\$PWD/.cache/example/lambda-function" "\$@"\n} );
  chmod 0755, "$dir/bin/make";

  my ( $status, $output ) = alr_builder(qw(run invoke PAYLOAD=payload.json));
  is( $status, 0, 'exit status' )
    or diag($output);
  like(
    $output,
    qr/^\Q{"text":"100% \E\xe2\x98\xba\\n"}\ninvoke\scomplete/xsm,
    'the same bytes, and a newline before the summary'
  );

  local $ENV{FAIL} = 1;
  ( $status, $output ) = alr_builder(qw(run invoke PAYLOAD=payload.json));
  isnt( $status, 0, 'function fails' );
  like( $output, qr/API\sERROR[(]500[)]/xsm, 'with the reason' );
};

########################################################################
subtest 'clear-cache' => sub {
########################################################################
  local $ENV{PATH} = "$dir/bin:$ENV{PATH}";
  delete local @ENV{qw(ALR_STATUS_FD MODULE_NAME DIST_NAME MAKEFLAGS MAKELEVEL)};

  # everything that a recipe saves
  my %saved = map { $_ => 1 } map { slurp_file($_) =~ /^\$[(]CACHE_DIR[)]\/([\w-]+)/xsmg } glob "$share/*.mk";
  cmp_ok( scalar keys %saved, q{>}, 40, 'found what recipes save' );

  foreach my $name ( keys %saved ) {
    write_file( "$cache/$name", q{} );
    chmod 0444, "$cache/$name";
  }

  my @logs = glob "$cache/build-*.log";
  ok( scalar @logs, 'there are logs' );

  unlink "$dir/calls", "$dir/Example-1.0.0.tar.gz";

  my ( $status, $output ) = alr_builder('clear-cache');

  is( $status, 0, 'exit status, although there is no tarball' );
  is( $output, "Forgot what was built for example. Nothing in AWS was changed.\n", 'says what it did' );
  is_deeply( [ glob "$cache/*" ], \@logs, 'only the logs are left' );
  ok( -e "$dir/lambda.env", 'the configuration is kept' );
  ok( !-e "$dir/calls",     'AWS is not called' );
};

########################################################################
# A project may use any tool to make its tarball
########################################################################
subtest "the project's Makefile" => sub {
########################################################################
  my $project = tempdir( CLEANUP => 1 );

  make_path("$project/bin");

  foreach my $program (qw(alr-helper docker)) {
    write_file( "$project/bin/$program", "#!/bin/bash\nexit 0\n" );
    chmod 0755, "$project/bin/$program";
  }

  foreach my $file (qw(lambda.env policies Example-1.0.0.tar.gz)) {
    write_file( "$project/$file", q{} );
  }

  write_file( "$project/Makefile.builder", "FRAMEWORK_DIR := $share\ninclude $share/Makefile.mk\n" );

  local $ENV{PATH} = "$project/bin:$ENV{PATH}";
  delete local @ENV{qw(ALR_STATUS_FD MODULE_NAME DIST_NAME DIST_TARBALL MAKEFLAGS MAKELEVEL OVERLAY)};

  my $variables = 'HANDLER_CLASS=Example FUNCTION_NAME=example AWS_ACCOUNT=1 QUEUE_NAME=q BUCKET_NAME=b TOPIC_NAME=t'
    . q{ LISTENER_ARN=l ALB_PATH=/x OVERLAY=o SCHEDULE_EXPRESSION='rate(1)'};

  my %makefiles = ( 'none' => undef, 'from another tool' => "all:\n\techo wrong Makefile\n" );

  foreach my $name ( sort keys %makefiles ) {
    unlink "$project/Makefile";

    if ( $makefiles{$name} ) {
      write_file( "$project/Makefile", $makefiles{$name} );
    }

    foreach my $type (qw(alb eventbridge s3-direct s3-sqs ses-s3 sns sqs)) {
      foreach my $target (qw(lambda-pipeline lambda-teardown update-function update-lambda-configuration)) {
        my $output = qx{make -n -C '$project' -f Makefile.builder TRIGGER_TYPE=$type $variables $target 2>&1};

        is( $CHILD_ERROR, 0, "$name: $type $target" )
          or diag( $output =~ /([^\n]*[*]{3}[^\n]*)/xsm );
      }
    }
  }
};

done_testing;

1;
