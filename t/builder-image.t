use strict;
use warnings;

use Cwd qw(abs_path);
use English qw(-no_match_vars);
use File::Spec;
use File::Temp qw(tempdir);
use File::Which qw(which);
use Test::More;

plan skip_all => 'GNU make required'
  if !which('make');

# Use the distribution under test, never an older installed share directory.
my $share = abs_path('share');

BAIL_OUT('missing distribution share directory')
  if !defined $share || !-f "$share/Makefile.mk" || !-f "$share/Dockerfile";

my $project = tempdir( CLEANUP => 1 );

foreach my $name (qw(lambda.env example.tar.gz)) {
  my $path = File::Spec->catfile( $project, $name );
  open my $fh, '>', $path or die "open $path: $OS_ERROR";
  close $fh or die "close $path: $OS_ERROR";
}

########################################################################
subtest 'builder image argument' => sub {
########################################################################
  local $ENV{BUILDER_IMAGE};
  delete $ENV{BUILDER_IMAGE};

  foreach my $image ( q{}, 'custom-builder:latest' ) {
    my @override = $image ? ("BUILDER_IMAGE=$image") : ();
    my $expected = $image || 'debian:trixie-slim';

    open my $fh, '-|', 'make', '-n', '-C', $project,
      '-f', "$share/Makefile.mk", "FRAMEWORK_DIR=$share",
      'HANDLER_CLASS=Example', 'FUNCTION_NAME=example', 'TRIGGER_TYPE=sqs',
      "DIST_TARBALL=$project/example.tar.gz", 'AWS_ACCOUNT=123456789012', @override, 'image'
      or die "make: $OS_ERROR";

    my $output = join q{}, <$fh>;

    ok( close $fh, 'image recipe available' );
    like( $output, qr/--build-arg BUILDER_IMAGE="\Q$expected\E"/, 'builder image passed to Docker' );
  }

  open my $fh, '<', "$share/Dockerfile" or die "open Dockerfile: $OS_ERROR";
  my $dockerfile = join q{}, <$fh>;
  close $fh or die "close Dockerfile: $OS_ERROR";

  like( $dockerfile, qr/^ARG BUILDER_IMAGE=debian:trixie-slim$/m, 'Dockerfile default preserved' );
  like( $dockerfile, qr/^FROM \$\{BUILDER_IMAGE\} AS builder$/m, 'Docker build stage uses configurable image' );

  return;
};

########################################################################
subtest 'modules' => sub {
########################################################################
  open my $fh, '<', "$share/Dockerfile" or die "open Dockerfile: $OS_ERROR";
  my $dockerfile = join q{}, <$fh>;
  close $fh or die "close Dockerfile: $OS_ERROR";

  $dockerfile =~ s/^\s*[#][^\n]*\n//xsmg;
  $dockerfile =~ s/\\\n//xsmg;

  my @installs = $dockerfile =~ /(cpm\sinstall\s[^;\n]*)/xsmg;

  is( scalar @installs, 3, 'dependencies, distribution and requires.reinstall' );

  foreach my $install (@installs) {
    like( $install, qr/\s--use-install-command\s/xsm,       'runs postambles' );
    like( $install, qr/\s-L\s\/usr\/src\/app\/local\s/xsm,  'where the image has them' );
    like( $install, qr/\s--show-build-log-on-failure\s/xsm, 'says why it fails' );

    foreach my $resolver ( q{}, '02packages,https://cpan.example.com/orepan2' ) {
      local $ENV{RESOLVER} = $resolver;

      open my $sh, '-|', 'sh', '-c', qq{cpm() { printf '%s\\n' "\$@"; }; cat() { :; }; $install}
        or die "sh: $OS_ERROR";

      my $arguments = join q{}, <$sh>;
      close $sh or die "close sh: $OS_ERROR";

      if ($resolver) {
        like( $arguments, qr/^--resolver\n\Q$resolver\E$/xsm, 'uses RESOLVER' );
      }
      else {
        unlike( $arguments, qr/resolver|^$/xsm, 'uses CPAN' );
      }
    }
  }

  unlike( $dockerfile, qr/https?:\/\/cpan/xsm, 'does not have a mirror of its own' );

  # Functions share a cache, so there must be no installed modules in it
  my @caches = $dockerfile =~ /--mount=type=cache,target=(\S+)/xsmg;
  is_deeply( \@caches, ['/root/.perl-cpm/cache'], 'only downloads are cached' );
};

done_testing;

1;
