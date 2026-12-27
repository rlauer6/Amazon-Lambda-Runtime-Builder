use strict;
use warnings;

use Cwd qw(abs_path);
use English qw(-no_match_vars);
use File::ShareDir qw(dist_dir);
use File::Temp qw(tempdir);
use File::Which qw(which);
use JSON::PP qw(decode_json);
use Test::More;

plan skip_all => 'GNU make required'
  if !which('make');

my $share = -f 'share/lambda-mapping.yml'
  ? abs_path('share')
  : dist_dir('Amazon-Lambda-Runtime-Builder');

my $project = tempdir( CLEANUP => 1 );

foreach my $name (qw(Makefile lambda.env cpanfile policies example.tar.gz)) {
  open my $fh, '>', "$project/$name"
    or die "$name: $OS_ERROR";

  if ( $name eq 'Makefile' ) {
    print {$fh} "include $share/Makefile.mk\n";
  }

  close $fh;
}

my $trigger_types = eval {
  open my $fh, '<', "$share/policies.json"
    or die "policies.json: $OS_ERROR";

  local $RS = undef;

  return decode_json(<$fh>)->{trigger_type_map};
};

ok( $trigger_types && %{$trigger_types}, 'found the trigger types' )
  or BAIL_OUT($EVAL_ERROR);

# Every trigger type must remove what every pipeline creates. Make only
# prints the recipes; nothing is deleted.
foreach my $type ( sort keys %{$trigger_types} ) {
  open my $fh, '-|', 'make', '-n', '-C', $project,
    "FRAMEWORK_DIR=$share", "TRIGGER_TYPE=$type", 'HANDLER_CLASS=Example', 'FUNCTION_NAME=example',
    "DIST_TARBALL=$project/example.tar.gz", 'AWS_ACCOUNT=123456789012', 'lambda-teardown'
    or die "make: $OS_ERROR";

  my $output = do { local $RS = undef; <$fh> };

  ok( close $fh, "$type dry run" );

  like(
    $output,
    qr/delete-function\sexample\s.*detach-all-policies\sexample-role\s.*delete-role\sexample-role\s.*delete-repo\sexample\s/xsm,
    "$type removes the function, role and repository"
  );
}

done_testing;

1;
