use strict;
use warnings;

# The documentation shows how to make the distribution of a new project
# with ExtUtils::MakeMaker. Do what it says, and see if we can use it.

use Cwd qw(abs_path cwd);
use English qw(-no_match_vars);
use File::Basename qw(dirname);
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use Test::More;

use Amazon::Lambda::Runtime::Builder;
use Amazon::Lambda::Runtime::Builder::Helper;

my $share = abs_path( dirname(__FILE__) . '/../share' );
my $guide = "$share/../GETTING-STARTED.md";
my $dir   = tempdir( CLEANUP => 1 );
my $home  = cwd;

no warnings qw(redefine once);
*Amazon::Lambda::Runtime::Builder::dist_dir = sub { return $share; };

require Amazon::Lambda::Runtime::Builder::Policies;
*Amazon::Lambda::Runtime::Builder::Policies::dist_file = sub { return "$share/$_[1]"; };

# we may be running in the make of our own build
delete @ENV{qw(MAKEFLAGS MFLAGS MAKELEVEL MAKEFILES MODULE_NAME PERL_MM_OPT VERSION)};

########################################################################
sub read_file {
########################################################################
  my ($file) = @_;

  open my $fh, '<', $file
    or die "$file: $OS_ERROR";

  local $RS = undef;

  return scalar <$fh>;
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
sub run {
########################################################################
  my ( $class, @args ) = @_;

  my $pid = open my $in, '-|'
    // die $OS_ERROR;

  if ( !$pid ) {
    open STDERR, '>&', \*STDOUT or die $OS_ERROR;
    local @ARGV = @args;
    my $rc = eval { $class->main; };
    print $EVAL_ERROR ? "died: $EVAL_ERROR" : "rc=$rc\n";
    exit 0;
  }

  my $output = do { local $RS = undef; <$in> };
  close $in;

  return $output;
}

########################################################################
# The first example that matches
########################################################################
sub example {
########################################################################
  my ( $text, $regexp ) = @_;

  my @examples
    = $text =~ /^=head1/xsm
    ? map {s/^[ ]{2}//xsmgr} $text =~ /((?:^[ ]{2}[^\n]*\n|^\n)+)/xsmg
    : $text =~ /^```\w*\n(.*?)^```$/xsmg;

  my ($example) = grep { $_ =~ $regexp } @examples;

  return ( $example // q{} ) =~ s/\A\n+|\n+\z//xsmgr . "\n";
}

my $builder = $INC{'Amazon/Lambda/Runtime/Builder.pm'} =~ s/[.]pm\z//xsmr;

my @documents = ( [ 'Tutorial.pm' => "$builder/Tutorial.pm", MyApp => 's3-direct', 'S3' ] );

if ( -e $guide ) {
  push @documents, [ 'GETTING-STARTED.md' => $guide, HelloLambda => 'eventbridge', 'EventBridge' ];
}

foreach my $document (@documents) {
  my ( $name, $file, $app, $trigger, $class ) = @{$document};

  subtest $name => sub {
    my $text = read_file($file);
    my $root = "$dir/$app";
    my $dist = "$app-Lambda-Handler-1.0.0";

    my $output = run( 'Amazon::Lambda::Runtime::Builder', '--force', '--install-dir', $root, 'install', $app, $trigger );
    like( $output, qr/^rc=0$/xsm, 'a new project' ) or diag $output;

    my $makefile = example( $text, qr/^WriteMakefile/xsm );
    like( $makefile, qr/\Ause\sstrict.*^[)];$/xsm, 'Makefile.PL' ) or return;

    my $manifest = example( $text, qr/^MANIFEST$/xsm );
    like( $manifest, qr/^lib/xsm, 'MANIFEST' ) or return;

    chdir $root;
    write_file( 'Makefile.PL',        $makefile );
    write_file( 'MANIFEST',           $manifest );
    write_file( 'lambda-handler.env', "SECRET=1\n" );

    # you do it again whenever you change your code
    foreach my $time (qw(first second)) {
      $output = qx{$EXECUTABLE_NAME Makefile.PL 2>&1 </dev/null && make dist 2>&1 </dev/null};
      is( $CHILD_ERROR, 0, "$time make dist" ) or diag $output;
    }

    is_deeply( [ glob '*.tar.gz' ], ["$dist.tar.gz"], 'has the name that a build looks for' );

    my @files = map {s{^\Q$dist\E/}{}xsmr} grep { !m{/$}xsm } split /\n/xsm, qx{tar tzf $dist.tar.gz};
    is_deeply(
      [ sort @files ],
      [ sort 'MANIFEST', 'META.json', 'META.yml', 'Makefile.PL', "lib/$app/Lambda/Handler.pm",
        "lib/$app/Lambda/Handler/Event/$class.pm"
      ],
      'only the files that it should have'
    );

    my @helper = ( 'Amazon::Lambda::Runtime::Builder::Helper', '--tarball', "$dist.tar.gz" );

    like( run( @helper, 'check', "lib/$app/Lambda/Handler.pm" ), qr/^rc=0$/xsm, 'the handler is found' );

    my $cpanfile = run( @helper, 'create-cpanfile' );

    # every module that isn't ours or part of perl
    my %uses = map { $_ => 1 } map { read_file($_) =~ /^use\s(?:parent\sqw[(])?(Amazon::[\w:]+)/xsmg } grep {/[.]pm$/xsm} @files;

    foreach my $module ( sort grep { !/^Amazon::Lambda::Runtime::/xsm } keys %uses ) {
      like( $cpanfile, qr/^requires\sq[{]\Q$module\E[}]/xsm, "$module is installed" );
    }

    chdir $home;

    done_testing;
  };
}

done_testing;

1;
