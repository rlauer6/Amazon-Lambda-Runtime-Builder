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

make_path( "$dir/bin", $cache );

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
  my (@args) = @_;

  my $command = join q{ }, 'make', '-C', $dir, "FRAMEWORK_DIR=$share", "DIST_TARBALL=$dir/example.tar.gz",
    qw(HANDLER_CLASS=Example FUNCTION_NAME=example AWS_ACCOUNT=1), @args, '2>&1';

  return scalar qx{$command};
}

write_file( "$dir/lambda.env",     q{} );
write_file( "$dir/example.tar.gz", q{} );
write_file( "$dir/Makefile",       "include $share/Makefile.mk\n\nshow:\n\t\@echo \"rule=\$(RULE_NAME)\"\n" );

like( run_make(qw(-n image TRIGGER_TYPE=sns NOCACHE=--no-cache)), qr/docker\sbuild\s--no-cache/xsm, 'NOCACHE' );
unlike( run_make(qw(-n image TRIGGER_TYPE=sns)), qr/--no-cache/xsm, 'only if you ask' );
like( run_make(qw(-s show TRIGGER_TYPE=eventbridge)), qr/^rule=example-rule$/xsm, 'RULE_NAME' );

########################################################################
# make runs each line of a recipe in its own shell, so each must be a
# complete command
########################################################################
subtest 'shell syntax' => sub {
########################################################################
  my @variables
    = qw(QUEUE_NAME=q BUCKET_NAME=b TOPIC_NAME=t LISTENER_ARN=l ALB_PATH=/x OVERLAY=o SCHEDULE_EXPRESSION='rate(1)');
  my %targets = map { $_ => [qw(lambda-pipeline lambda-teardown)] } qw(s3-sqs sqs eventbridge s3-direct ses-s3 sns alb);

  $targets{sqs} = [ @{ $targets{sqs} }, qw(lambda-function-url lambda-function-url-teardown log-group) ];

  write_file( "$dir/policies", "AWSLambdaBasicExecutionRole\n" );

  # make runs a line that has $(MAKE) in it although this is a dry run
  foreach my $program (qw(alr-helper docker)) {
    write_file( "$dir/bin/$program", "#!/bin/bash\necho \"$program \$*\" >> $dir/ran\n" );
    chmod 0755, "$dir/bin/$program";
  }

  local $ENV{PATH} = "$dir/bin:$ENV{PATH}";

  foreach my $type ( sort keys %targets ) {
    foreach my $target ( @{ $targets{$type} } ) {
      my $output = run_make( qw(-n --no-print-directory), $target, "TRIGGER_TYPE=$type", @variables );
      is( $CHILD_ERROR, 0, "$type: $target" )
        or diag( $output =~ /([^\n]*[*]{3}[^\n]*)/xsm );

      my @commands = split /(?<!\\)\n/xsm, $output;
      cmp_ok( scalar @commands, q{>}, 0, "$type: $target has commands" );

      my @errors;

      foreach my $command (@commands) {
        write_file( "$dir/command", "$command\n" );
        my $error = qx{bash -n '$dir/command' 2>&1};

        if ($CHILD_ERROR) {
          push @errors, "$error$command";
        }
      }

      is_deeply( \@errors, [], "$type: $target can run" );
    }
  }

  ok( !-e "$dir/ran", 'nothing is run' );
};

########################################################################
subtest 'ALB listener rule' => sub {
########################################################################
  # Prints the rule in RULE for a lookup, and records changes
  write_file( "$dir/bin/alr-helper", <<'END_OF_SCRIPT' );
#!/bin/bash
[[ "$1" = "--report-step" ]] && shift 2
case "$1" in
  get-alb-listener-rule)    [[ "$RULE" = *"${3#target-group:}"* ]] && echo "$RULE" ;;
  modify-alb-listener-rule) echo "$RULE" ;;
  create-alb-listener-rule) echo "$*" >> calls; echo '{"RuleArn":"new"}' ;;
esac
exit 0
END_OF_SCRIPT

  write_file( "$dir/bin/dnk", "#!/bin/bash\n[[ \"\$2\" = TargetGroupArn ]] && echo arn:ours\nexit 0\n" );
  chmod 0755, "$dir/bin/alr-helper", "$dir/bin/dnk";

  local $ENV{PATH} = "$dir/bin:$ENV{PATH}";

  my %expected = (
    'none'          => [ q{},                                                                       'new' ],
    'ours'          => [ '{"RuleArn":"found","Actions":[{"TargetGroupArn":"arn:ours"}]}',           'found' ],
    'another app'   => [ '{"RuleArn":"theirs","Actions":[{"TargetGroupArn":"arn:theirs"}]}',        'new' ],
  );

  foreach my $name ( sort keys %expected ) {
    my ( $rule, $arn ) = @{ $expected{$name} };

    foreach my $file (qw(alb-listener-rule alb-listener-rule.settings)) {
      unlink "$cache/$file";
    }

    unlink "$dir/calls";

    local $ENV{RULE} = $rule;

    my $output = run_make( qw(TRIGGER_TYPE=alb LISTENER_ARN=listener ALB_PATH=/x), '-o', "$cache/alb-target-group-registration",
      "$cache/alb-listener-rule" );

    open my $fh, '<', "$cache/alb-listener-rule"
      or do { fail($name); diag $output; next; };

    like( scalar <$fh>, qr/"RuleArn":"$arn"/xsm, "$name: use the right rule" );
    is( -e "$dir/calls" ? 1 : 0, $arn eq 'new' ? 1 : 0, "$name: create one only if needed" );
  }

  done_testing;
};

########################################################################
subtest 'dry run' => sub {
########################################################################
  require Amazon::Lambda::Runtime::Builder::Helper;

  no warnings 'redefine';

  my @calls;

  local *Amazon::Lambda::Runtime::Builder::Helper::_sqs = sub { return bless {}, 'Local::AWS'; };
  local *Amazon::Lambda::Runtime::Builder::Helper::_s3  = sub { return bless {}, 'Local::AWS'; };
  local *Local::AWS::AUTOLOAD = sub { our $AUTOLOAD; push @calls, 'called' if $Local::AWS::AUTOLOAD !~ /DESTROY/xsm; return {}; };

  open my $stderr, '>&', \*STDERR or die $OS_ERROR;
  open STDERR, '>', "$dir/stderr" or die $OS_ERROR;

  {
    local @ARGV = qw(--dryrun delete-queue orders);
    isnt( Amazon::Lambda::Runtime::Builder::Helper->main, 0, 'refuses if a command would make the change anyway' );

    @ARGV = qw(--dryrun delete-bucket files);
    isnt( Amazon::Lambda::Runtime::Builder::Helper->main, 0, 'S3 too' );
  }

  open STDERR, '>&', $stderr or die $OS_ERROR;

  is( scalar @calls, 0, 'and calls nothing' );

  open my $fh, '<', "$dir/stderr" or die $OS_ERROR;
  like( scalar <$fh>, qr/delete-queue\sdoes\snot\ssupport\s--dryrun/xsm, 'says so' );

  done_testing;
};

done_testing;

1;
