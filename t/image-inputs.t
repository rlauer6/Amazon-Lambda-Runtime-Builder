use strict;
use warnings;

use Cwd qw(abs_path);
use English qw(-no_match_vars);
use File::Basename qw(dirname);
use File::Copy qw(copy);
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use File::Which qw(which);
use Test::More;

plan skip_all => 'GNU make required'
  if !which('make');

# Use the distribution under test, never an older installed share directory.
my $source = abs_path( dirname(__FILE__) . '/../share' );
my $dir    = tempdir( CLEANUP => 1 );
my $share  = "$dir/share";
my $image  = "$dir/.cache/example/image";

make_path( "$dir/bin", $share );

# a copy, because one test changes the Dockerfile
foreach my $file ( glob "$source/*" ) {
  if ( -f $file ) {
    copy( $file, $share ) or die "$file: $OS_ERROR";
  }
}

########################################################################
sub write_file {
########################################################################
  my ( $file, $text, $mode ) = @_;

  open my $fh, $mode // '>', $file
    or die "$file: $OS_ERROR";

  print {$fh} $text;

  return close $fh;
}

########################################################################
# Returns the exit status and the docker build commands
########################################################################
sub run_make {
########################################################################
  my (@args) = @_;

  unlink "$dir/builds";

  my $command = join q{ }, 'make', '-C', $dir, "FRAMEWORK_DIR=$share",
    qw(HANDLER_CLASS=Example FUNCTION_NAME=example AWS_ACCOUNT=1),
    ( map {"'$_'"} @args ), '2>&1';

  my $output = qx{$command};
  my $status = $CHILD_ERROR >> 8;

  return ( $status, $output )
    if !-e "$dir/builds";

  open my $fh, '<', "$dir/builds"
    or die $OS_ERROR;

  my @builds = <$fh>;

  close $fh;

  return ( $status, $output, @builds );
}

########################################################################
sub builds {
########################################################################
  my ( $expected, $name, @args ) = @_;

  local $Test::Builder::Level = $Test::Builder::Level + 1; ## no critic

  my ( $status, $output, @builds ) = run_make( 'image', @args );

  is( scalar @builds, $expected, $name )
    or diag($output);

  is( $status, 0, "$name: exit status" );

  return $builds[0] // q{};
}

write_file( "$dir/bin/alr-helper", "#!/bin/bash\nexit 0\n" );

write_file( "$dir/bin/docker", <<'END_OF_SCRIPT' );
#!/bin/bash
case "$1 $2" in
  "build "*)         echo "$*" >> builds; printf '%s\n' "$@" > arguments; exit ${BUILD_STATUS:-0} ;;
  "image inspect")   [[ -n "$BASE_ID" ]] || exit 1; echo "$BASE_ID ${!#}" ;;
  "inspect "*)       echo "an image" ;;
esac
END_OF_SCRIPT

chmod 0755, "$dir/bin/alr-helper", "$dir/bin/docker";

write_file( "$dir/lambda.env",           q{} );
write_file( "$dir/Example-1.0.0.tar.gz", q{} );
write_file( "$dir/Makefile",             "include $share/Makefile.mk\n\ntwice:\n\t\$(MAKE) image\n\t\$(MAKE) image\n" );

local $ENV{PATH}    = "$dir/bin:$ENV{PATH}";
local $ENV{BASE_ID} = 'sha256:1';

# make uses these from the environment, and what runs the tests may set
# them. cpan-maker sets MODULE_NAME.
delete local @ENV{
  qw(ALRB_RUN_ID ALR_STATUS_FD BUILDER_HOME BUILDER_IMAGE CACHE_BUST DIST_NAME
    DIST_TARBALL EXTRA_BUILD_PACKAGES EXTRA_RUNTIME_PACKAGES LAMBDA_ENV MAKEFLAGS
    MAKELEVEL MFLAGS MODULE_NAME NOCACHE OVERLAY PLATFORM_IMAGE REPO_NAME RESOLVER)
};

########################################################################
subtest 'changes' => sub {
########################################################################
  builds( 1, 'first time' );
  builds( 0, 'no change' );

  my @settings = ('EXTRA_RUNTIME_PACKAGES=libpq5 libgd3');
  builds( 1, 'EXTRA_RUNTIME_PACKAGES', @settings );
  builds( 0, 'no change',              @settings );

  foreach my $setting (
    'EXTRA_BUILD_PACKAGES=libpq-dev', 'RESOLVER=02packages,https://example.com',
    'BUILDER_IMAGE=builder',          'PLATFORM_IMAGE=platform'
  ) {
    push @settings, $setting;
    builds( 1, $setting,    @settings );
    builds( 0, 'no change', @settings );
  }

  builds( 1, 'settings removed' );

  write_file( "$dir/requires.reinstall", "Foo\@1.0\n" );
  builds( 1, 'requires.reinstall: new' );
  write_file( "$dir/requires.reinstall", "Foo\@1.1\n" );
  builds( 1, 'requires.reinstall: changed' );
  unlink "$dir/requires.reinstall";
  builds( 1, 'requires.reinstall: removed' );

  write_file( "$share/Dockerfile", "# changed\n", '>>' );
  builds( 1, 'Dockerfile' );

  $ENV{BASE_ID} = 'sha256:2';
  builds( 1, 'base image' );
  builds( 0, 'no change' );
};

########################################################################
subtest 'CACHE_BUST' => sub {
########################################################################
  like( builds( 1, 'new value', 'CACHE_BUST=1' ), qr/CACHE_BUST=1\s/xsm, 'passed to docker' );
  builds( 0, 'same value', 'CACHE_BUST=1' );
  builds( 0, 'no value' );
  builds( 1, 'another value', 'CACHE_BUST=2' );

  # otherwise Docker has a layer with the old modules
  like( builds( 1, 'another change', 'EXTRA_RUNTIME_PACKAGES=libpq5' ), qr/CACHE_BUST=2\s/xsm, 'the last value is used again' );
  builds( 1, 'and back' );
};

########################################################################
subtest 'NOCACHE' => sub {
########################################################################
  like( builds( 1, 'always builds', 'NOCACHE=--no-cache' ), qr/build\s--no-cache/xsm, 'passed to docker' );
  builds( 1, 'and again', 'NOCACHE=--no-cache' );
  builds( 0, 'only if you ask' );

  my ( $status, $output, @builds ) = run_make( 'twice', 'NOCACHE=--no-cache' );
  is( scalar @builds, 1, 'a pipeline builds once' )
    or diag($output);
};

########################################################################
subtest 'RESOLVER' => sub {
########################################################################
  my $resolver = '02packages,https://cpan.example.com/orepan2';

  foreach my $value ( $resolver, q{} ) {
    builds( 1, "'$value'", $value ? "RESOLVER=$value" : () );

    open my $fh, '<', "$dir/arguments"
      or die $OS_ERROR;

    my @arguments = map { chomp; $_ } <$fh>;

    is_deeply( [ grep {/resolver|02packages/xsmi} @arguments ], ["RESOLVER=$value"], 'one argument, without quotes' );
  }
};

########################################################################
subtest 'the build fails' => sub {
########################################################################
  local $ENV{BUILD_STATUS} = 1;

  # docker inspect finds the last image that worked
  my ($status) = run_make( 'image', 'CACHE_BUST=3' );

  isnt( $status, 0, 'make fails' );
  ok( !-e $image, 'and the image is not done' );

  $ENV{BUILD_STATUS} = 0;
  like( builds( 1, 'tries again' ), qr/CACHE_BUST=3\s/xsm, 'with the same request' );
  ok( -e $image, 'done' );
};

########################################################################
subtest 'clean' => sub {
########################################################################
  my ($status) = run_make('clean');

  is( $status, 0, 'exit status' );
  ok( !-e "$image-inputs", 'image-inputs is removed' );
};

done_testing;

1;
