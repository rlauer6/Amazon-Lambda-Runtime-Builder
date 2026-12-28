use strict;
use warnings;

use Cwd qw(abs_path);
use English qw(-no_match_vars);
use File::ShareDir qw(dist_dir);
use File::Temp qw(tempdir);
use File::Which qw(which);
use Test::More;

plan skip_all => 'GNU make required'
  if !which('make');

my $share = -f 'share/lambda-mapping.yml'
  ? abs_path('share')
  : dist_dir('Amazon-Lambda-Runtime-Builder');

my $dir = tempdir( CLEANUP => 1 );

# The project's region must reach the commands that create resources.
foreach my $region ( undef, 'us-west-2' ) {
  my %files = (
    'Makefile'       => "include $share/Makefile.mk\n\nshow-region:\n\t\@echo \"\$\$AWS_REGION \$\$AWS_DEFAULT_REGION\"\n",
    'lambda.env'     => $region ? "REGION                  = $region\n" : q{},
    'example.tar.gz' => q{},
  );

  foreach my $name ( keys %files ) {
    open my $fh, '>', "$dir/$name"
      or die "$name: $OS_ERROR";

    print {$fh} $files{$name};

    close $fh;
  }

  foreach my $environment ( undef, 'eu-west-1' ) {
    local %ENV = %ENV;
    delete @ENV{qw(REGION AWS_REGION AWS_DEFAULT_REGION)};

    if ($environment) {
      @ENV{qw(AWS_REGION AWS_DEFAULT_REGION)} = ( $environment, $environment );
    }

    open my $fh, '-|', 'make', '-s', '-C', $dir, "FRAMEWORK_DIR=$share", 'TRIGGER_TYPE=sns', 'HANDLER_CLASS=Example',
      'FUNCTION_NAME=example', "DIST_TARBALL=$dir/example.tar.gz", 'AWS_ACCOUNT=1', 'show-region'
      or die "make: $OS_ERROR";

    my $output = <$fh>;
    close $fh;
    chomp $output;

    my $expected = $region // 'us-east-1';
    is( $output, "$expected $expected", sprintf 'project: %s, environment: %s', $region // 'not set', $environment // 'not set' );
  }
}

done_testing;

1;
