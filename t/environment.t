use strict;
use warnings;

use Amazon::Lambda::Runtime::Builder;
use Cwd qw(getcwd);
use English qw(-no_match_vars);
use File::Temp qw(tempdir);
use File::Which qw(which);
use Test::More;

plan skip_all => 'GNU make required'
  if !which('make');

########################################################################
package Local::Builder;
########################################################################

use parent -norequire, qw(Amazon::Lambda::Runtime::Builder);

sub get_args { return @{ $_[0]->{args} }; }

########################################################################
package main;
########################################################################

my $dir = tempdir( CLEANUP => 1 );
my $cwd = getcwd;

my %files = (
  'lambda.env' => "# comment\n\nFUNCTION_NAME = fn\nBUCKET_NAME   = project\n",
  'Makefile'   => "include lambda.env\n\nshow:\n\t\@echo \"\$(FUNCTION_NAME) \$(BUCKET_NAME) \$(ONLY_IN_SHELL)\"\n",
);

foreach my $name ( keys %files ) {
  open my $fh, '>', "$dir/$name"
    or die $OS_ERROR;

  print {$fh} $files{$name};
  close $fh;
}

chdir $dir
  or die $OS_ERROR;

# The builder reports on what make builds or tears down, so they must
# never disagree about what that is.
my %expected = (
  'nothing set'                 => [ {}, [], 'fn project ' ],
  'set in the shell'            => [ { BUCKET_NAME => 'shell', FUNCTION_NAME => 'other' }, [], 'fn project ' ],
  'only in the shell'           => [ { ONLY_IN_SHELL => 'yes' }, [], 'fn project yes' ],
  'on the command line'         => [ {}, ['BUCKET_NAME=argument'], 'fn argument ' ],
  'command line over the shell' => [ { BUCKET_NAME => 'shell' }, ['BUCKET_NAME=argument'], 'fn argument ' ],
);

foreach my $name ( sort keys %expected ) {
  my ( $environment, $args, $text ) = @{ $expected{$name} };

  local %ENV = ( %ENV, %{$environment} );

  my @args = @{$args};

  open my $fh, '-|', 'make', '-s', 'show', @args
    or die $OS_ERROR;

  chomp( my $make = <$fh> );
  close $fh;

  my $builder = bless { args => \@args }, 'Local::Builder';
  $builder->_load_lambda_env;

  is( $make, $text, "$name: make" );
  is( join( q{ }, map { $_ // q{} } @ENV{qw(FUNCTION_NAME BUCKET_NAME ONLY_IN_SHELL)} ), $text, "$name: builder" );
}

chdir $cwd
  or die $OS_ERROR;

done_testing;

1;
