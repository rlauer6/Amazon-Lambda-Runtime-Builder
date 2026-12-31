use strict;
use warnings;

# A build creates perl-lambda-base if it isn't on this machine.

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

# what Amazon::Lambda::Runtime installs
my $dockerfile = "$dir/lib/auto/share/dist/Amazon-Lambda-Runtime/Dockerfile";

make_path( "$dir/bin", dirname($dockerfile), "$dir/lib/Amazon/Lambda" );

########################################################################
sub write_file {
########################################################################
  my ( $file, $text, $mode ) = @_;

  open my $fh, '>', $file
    or die "$file: $OS_ERROR";

  print {$fh} $text;

  close $fh
    or die "$file: $OS_ERROR";

  if ($mode) {
    chmod $mode, $file;
  }

  return;
}

########################################################################
# Images are files. An image has what its Dockerfile has.
########################################################################
write_file( "$dir/bin/docker", <<'END_OF_SCRIPT', 0755 );
#!/bin/bash
case "$1 $2" in
  "image inspect") [[ -e "image-${!#}" ]] && cat "image-${!#}" ;;
  "build "*)
    echo "$* ATTESTATIONS=$BUILDX_NO_DEFAULT_ATTESTATIONS" >> builds
    [[ -n "$BUILD_FAILS" ]] && exit 1
    while [[ $# -gt 0 ]]; do [[ "$1" = "-t" ]] && tag="$2"; shift; done
    [[ "$tag" = *:* ]] || tag="$tag:latest"
    if [[ "$tag" = perl-lambda-base:latest ]]; then cat; date +%N; else echo "$tag"; fi > "image-$tag"
    ;;
  "inspect "*) echo "an image" ;;
esac
END_OF_SCRIPT

write_file( "$dir/bin/alr-helper", <<'END_OF_SCRIPT', 0755 );
#!/bin/bash
[[ "$1" = report-step ]] && echo "$*" >&2 && exit 0
echo "1.dkr/$3"
END_OF_SCRIPT

# finds Debian packages, if you have it
write_file( "$dir/bin/cpan-sysdeps", "#!/bin/bash\nexit 0\n", 0755 );

write_file( "$dir/lib/Amazon/Lambda/Runtime.pm", "package Amazon::Lambda::Runtime;\nour \$VERSION = '2.4.0';\n1;\n" );
write_file( $dockerfile,                         "# from the runtime\n" );

write_file( "$dir/lambda.env",           q{} );
write_file( "$dir/Example-1.0.0.tar.gz", q{} );
write_file( "$dir/Makefile",             "include $share/Makefile.mk\n" );

local $ENV{PATH}     = "$dir/bin:$ENV{PATH}";
local $ENV{PERL5LIB} = join q{:}, "$dir/lib", $ENV{PERL5LIB} || ();

# make uses these from the environment, and what runs the tests may set them
delete local @ENV{
  qw(ALRB_RUN_ID ALR_STATUS_FD BASE_DOCKERFILE BASE_IMAGE BUILDER_HOME BUILDER_IMAGE
    BUILDX_NO_DEFAULT_ATTESTATIONS CACHE_BUST DIST_NAME DIST_TARBALL LAMBDA_ENV MAKEFLAGS
    MAKELEVEL MFLAGS MODULE_NAME NOCACHE OVERLAY PLATFORM_IMAGE PLATFORM_REPO REPO_NAME RESOLVER)
};

########################################################################
# Returns the exit status, the output and the docker build commands
########################################################################
sub run_make {
########################################################################
  my (@args) = @_;

  unlink "$dir/builds";

  my $command = join q{ }, 'make', '-C', $dir, "FRAMEWORK_DIR=$share",
    qw(HANDLER_CLASS=Example FUNCTION_NAME=example AWS_ACCOUNT=1), ( map {"'$_'"} @args ), '2>&1';

  my $output = qx{$command};
  my $status = $CHILD_ERROR >> 8;

  open my $fh, '<', "$dir/builds"
    or return ( $status, $output );

  chomp( my @builds = <$fh> );

  return ( $status, $output, @builds );
}

########################################################################
sub base_image {
########################################################################
  open my $fh, '<', "$dir/image-perl-lambda-base:latest"
    or return q{};

  return scalar <$fh>;
}

########################################################################
subtest 'not on this machine' => sub {
########################################################################
  {
    local $ENV{BUILD_FAILS} = 1;

    my ( $status, $output, @builds ) = run_make('image');
    isnt( $status, 0, 'stops if it can not be built' );
    is( scalar @builds, 1, 'and does not build the handler image' );
  }

  my ( $status, $output, @builds ) = run_make( 'image', 'RESOLVER=02packages,https://example.com' );

  is( $status,        0, 'exit status' ) or diag $output;
  is( scalar @builds, 2, 'two images' )  or diag $output;

  like( $builds[0], qr/-t\sperl-lambda-base:latest\s-\s/xsm,            'first the base' );
  like( $builds[0], qr/ALR_VERSION=2[.]4[.]0\s/xsm,                     'with the version that is installed' );
  like( $builds[0], qr{RESOLVER=02packages,https://example[.]com\s}xsm, 'and the RESOLVER' );
  like( $builds[1], qr/-t\sexample\s/xsm,                               'then the handler image' );
  is( scalar( grep {/ATTESTATIONS=1$/xsm} @builds ), 2,                      'without provenance data' );
  is( base_image(),                                  "# from the runtime\n", 'from the Dockerfile of the runtime' );
  like( $output, qr/report-step\sbase-image\sdone\sok/xsm, 'progress' );

  ( $status, $output, @builds ) = run_make( 'image', 'RESOLVER=02packages,https://example.com' );
  is( scalar @builds, 0, 'nothing to do' ) or diag $output;

  done_testing;
};

########################################################################
subtest 'base-image' => sub {
########################################################################
  my ( $status, $output, @builds ) = run_make('base-image');

  is( $status,        0, 'exit status' ) or diag $output;
  is( scalar @builds, 1, 'rebuilt' );
  like( $builds[0], qr/\Abuild\s--no-cache\s--pull\s/xsm, 'without the cache' );

  ( $status, $output, @builds ) = run_make( 'image', 'RESOLVER=02packages,https://example.com' );
  is( scalar @builds, 1, 'the handler image uses the new one' ) or diag $output;

  write_file( "$dir/Dockerfile.mine", "# mine\n" );
  run_make( 'base-image', 'BASE_DOCKERFILE=Dockerfile.mine' );
  is( base_image(), "# mine\n", 'BASE_DOCKERFILE' );

  ( $status, $output, @builds ) = run_make( 'base-image', 'BASE_DOCKERFILE=missing' );
  isnt( $status, 0, 'a file that does not exist' );
  like( $output, qr/ERROR:\smissing\snot\sfound/xsm, 'is an error' );

  done_testing;
};

########################################################################
subtest 'the runtime is too old' => sub {
########################################################################
  unlink "$dir/image-perl-lambda-base:latest";
  unlink $dockerfile;

  my ( $status, $output, @builds ) = run_make('image');
  isnt( $status, 0, 'make fails' );
  is( scalar @builds, 0, 'nothing is built' );
  like( $output, qr/install\sAmazon::Lambda::Runtime\s2[.]3[.]0/xsm, 'and says what to install' );

  done_testing;
};

########################################################################
subtest 'platform image' => sub {
########################################################################
  my @args = ( 'PLATFORM_IMAGE=mine', 'BASE_DOCKERFILE=Dockerfile.mine' );

  # an image of your own that has the runtime
  my ( $status, $output, @builds ) = run_make( 'image', @args );
  is( $status,        0, 'your own base' ) or diag $output;
  is( scalar @builds, 1, 'we do not build ours' );

  foreach my $test ( [ 'perl-lambda-base', 2 ], [ 'perl-lambda-base:latest AS x', 2 ], [ 'perl-lambda-base-mine', 1 ],
    [ 'debian', 1 ] ) {
    my ( $from, $expected ) = @{$test};

    unlink "$dir/image-perl-lambda-base:latest", "$dir/.cache/example/platform";
    write_file( "$dir/Dockerfile.platform", "FROM $from\n" );

    ( $status, $output, @builds ) = run_make( 'platform', @args );
    is( $status,        0,         "FROM $from" )                                  or diag $output;
    is( scalar @builds, $expected, $expected == 2 ? 'the base first' : 'no base' ) or diag $output;
  }

  ( $status, $output, @builds ) = run_make( 'image', 'PLATFORM_IMAGE=perl-lambda-base', 'BASE_DOCKERFILE=Dockerfile.mine' );
  is( scalar( grep {/-t\sperl-lambda-base:latest\s/xsm} @builds ), 1, 'PLATFORM_IMAGE is our base' ) or diag $output;

  done_testing;
};

done_testing;

1;
