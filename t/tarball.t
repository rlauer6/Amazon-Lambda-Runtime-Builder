use strict;
use warnings;

use Amazon::Lambda::Runtime::Builder::Helper;
use Archive::Tar;
use Cwd qw(abs_path);
use English qw(-no_match_vars);
use File::Basename qw(dirname);
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use File::Which qw(which);
use JSON::PP qw(encode_json);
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
sub tarball {
########################################################################
  my ( $name, $is_dist ) = @_;

  my $tar = Archive::Tar->new;
  $tar->add_data( "$name/lib/My/App.pm", "package My::App;\n" );

  if ($is_dist) {
    my %meta = ( name => 'My-App', version => '1', prereqs => { runtime => { requires => { 'JSON' => '2' } } } );
    $tar->add_data( "$name/META.json", encode_json( \%meta ) );
  }

  return $tar->write( "$dir/$name.tar.gz", COMPRESS_GZIP );
}

########################################################################
sub run_make {
########################################################################
  my (@args) = @_;

  my $command = join q{ }, 'make', '-s', '-C', $dir, "FRAMEWORK_DIR=$share", qw(TRIGGER_TYPE=sns HANDLER_CLASS=My::App),
    qw(MODULE_NAME=My::App FUNCTION_NAME=example AWS_ACCOUNT=1), @args, '2>&1';

  my $output = qx{$command};

  return ( $CHILD_ERROR, $output );
}

write_file( "$dir/bin/alr-helper",
  "#!/bin/bash\nexec '$EXECUTABLE_NAME' -MAmazon::Lambda::Runtime::Builder::Helper "
    . "-e 'exit Amazon::Lambda::Runtime::Builder::Helper->main' -- \"\$@\"\n" );
chmod 0755, "$dir/bin/alr-helper";

write_file( "$dir/lambda.env", q{} );
write_file( "$dir/Makefile",   "include $share/Makefile.mk\n\nshow:\n\t\@echo \"\$(notdir \$(DIST_TARBALL))\"\n" );

local $ENV{PATH}     = "$dir/bin:$ENV{PATH}";
local $ENV{PERL5LIB} = join q{:}, map { abs_path($_) } grep { !ref && -d } @INC;
delete @ENV{qw(DIST_TARBALL DIST_NAME ALR_STATUS_FD)};

########################################################################
subtest 'which one' => sub {
########################################################################
  my @others = qw(My-App-1.0.9-archive My-App-latest My-App-Extra-2.0.0 My-Application-3.0.0 My-App-2.0-src);

  foreach my $name (@others) {
    tarball($name);
  }

  my ( $error, $output ) = run_make('show');
  ok( $error, 'none of these is our distribution' );
  like( $output, qr/No\starball\snamed\sMy-App-VERSION[.]tar[.]gz/xsm, 'says what it looked for' );

  # each one is higher than the last
  foreach my $version (qw(1.0.1 1.0.2_01 1.0.9 1.0.10 v1.2.3 v1.2.4-TRIAL)) {
    tarball( "My-App-$version", 1 );

    ( $error, $output ) = run_make('show');
    is( $output, "My-App-$version.tar.gz\n", $version );
  }

  ( $error, $output ) = run_make( 'show', 'DIST_TARBALL=My-App-latest.tar.gz' );
  is( $output, "My-App-latest.tar.gz\n", 'you can still choose one' );

  # MODULE_NAME comes from CPAN::Maker::Bootstrapper
  ( $error, $output ) = run_make( 'show', 'MODULE_NAME=' );
  is( $output, "My-App-v1.2.4-TRIAL.tar.gz\n", 'the handler is enough to find it' );

  done_testing;
};

########################################################################
subtest 'cpanfile' => sub {
########################################################################
  my ( $error, $output ) = run_make( "$cache/cpanfile", "DIST_TARBALL=$dir/My-App-1.0.9-archive.tar.gz" );

  ok( $error, 'not a CPAN distribution' );
  like( $output, qr/My-App-1[.]0[.]9-archive[.]tar[.]gz\sis\snot\sa\sCPAN\sdistribution/xsm, 'clear message' );
  unlike( $output, qr/malformed/xsm, 'and only that' );
  like( $output, qr/step=done\sstatus=fail/xsm, 'the step failed' );
  ok( !-e "$cache/cpanfile" && !-e "$cache/cpanfile.tmp", 'nothing is left for the next build to use' );

  ( $error, $output ) = run_make("$cache/cpanfile");
  ok( !$error, 'the next build works' ) or diag $output;

  open my $fh, '<', "$cache/cpanfile"
    or die $OS_ERROR;

  is( join( q{}, <$fh> ), "requires q{JSON}, q{2};\n", 'and has our dependencies' );

  done_testing;
};

done_testing;

1;
