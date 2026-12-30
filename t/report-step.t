use strict;
use warnings;

use English qw(-no_match_vars);
use File::Basename qw(dirname);
use File::Temp qw(tempdir);
use Test::More;

my $dir    = tempdir( CLEANUP => 1 );
my $script = "$dir/helper.pl";
my $fd     = "$dir/status";

local $ENV{PERL5LIB} = join q{:}, map { ref $_ ? () : $_ } @INC;
delete local $ENV{ALR_STATUS_FD};

########################################################################
sub slurp_file {
########################################################################
  my ($file) = @_;

  open my $fh, '<', $file
    or die "$file: $OS_ERROR";

  local $RS = undef;

  my $content = <$fh>;

  close $fh;

  return $content // q{};
}

########################################################################
# Like a recipe: value="$(alr-helper ...)"
########################################################################
sub capture {
########################################################################
  my ( $args, $redirect ) = @_;

  my $command = sprintf q{value="$('%s' '%s' %s 2>'%s/stderr' %s)"; printf '%%s' "$value"}, $EXECUTABLE_NAME, $script, $args,
    $dir, $redirect // q{};

  my $value = qx{$command};

  return ( $value, slurp_file("$dir/stderr") );
}

open my $fh, '>', $script
  or die "$script: $OS_ERROR";

print {$fh} <<'END_OF_SCRIPT';
use strict;
use warnings;

package Local::ECR;

sub DescribeImages { return { imageDetails => [ { imagePushedAt => 1, imageDigest => 'sha256:abc' } ] }; }

package Local::Helper;

use Amazon::Lambda::Runtime::Builder::Helper;
use parent -norequire, qw(Amazon::Lambda::Runtime::Builder::Helper);

sub get_args        { return qw(repo filter=imageDigest); }
sub get_report_step { return 'image-digest'; }
sub command         { return 'describe-images'; }
sub _ecr            { return bless {}, 'Local::ECR'; }

package main;

my ($class) = @ARGV;

if ( $class eq 'Helper' ) {
  exit Local::Helper->cmd_ecr_describe_images;
}

require Amazon::Lambda::Runtime::Builder;
exit Amazon::Lambda::Runtime::Builder->cmd_report_step(qw(image start ok));
END_OF_SCRIPT

close $fh;

my $PROGRESS = "target=image-digest step=describe-images status=ok\n";

########################################################################
subtest 'make without alr-builder' => sub {
########################################################################
  my ( $value, $stderr ) = capture('Helper');

  is( $value,  'sha256:abc', 'a recipe gets only the value' );
  is( $stderr, $PROGRESS,    'progress is on stderr' );

  ( $value, $stderr ) = capture('Builder');

  is( $value,  q{},                                   'alr-builder report-step: nothing on stdout' );
  is( $stderr, "target=image step=start status=ok\n", 'alr-builder report-step: progress is on stderr' );
};

########################################################################
subtest 'make from alr-builder' => sub {
########################################################################
  local $ENV{ALR_STATUS_FD} = 3;

  my ( $value, $stderr ) = capture( 'Helper', "3>'$fd'" );

  is( $value,          'sha256:abc', 'a recipe gets only the value' );
  is( $stderr,         q{},          'nothing on stderr' );
  is( slurp_file($fd), $PROGRESS,    'progress is on the status channel' );
};

########################################################################
subtest 'recipes that capture stderr' => sub {
########################################################################
  # never an older installed share directory
  my $share = dirname(__FILE__) . '/../share';

  # It also has the progress, so it cannot be parsed
  my $streaming = slurp_file("$share/streaming.mk");

  unlike( $streaming, qr/--report-step\s\S+\sget-function-url-config/xsm, 'get-function-url-config' );
};

done_testing;

1;
