use strict;
use warnings;

# The documentation must keep up with the code. If this fails, document
# what you added.

use Cwd qw(abs_path);
use English qw(-no_match_vars);
use File::Basename qw(dirname);
use Test::More;

use Amazon::Lambda::Runtime::Builder;
use Amazon::Lambda::Runtime::Builder::Helper;

my $share = abs_path( dirname(__FILE__) . '/../share' );

# Set by the makefiles for themselves, or only useful for debugging
my %INTERNAL = map { $_ => 1 } qw(FRAMEWORK_DIR LAMBDA_ENV LAMBDA_YAML NO_ECHO);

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
sub source {
########################################################################
  my ($module) = @_;

  my $file = $INC{ $module =~ s{::}{/}xsmgr . '.pm' };
  my ( $code, $pod ) = split /^__END__$/xsm, read_file($file);

  my ($commands) = $code =~ /[%]commands\s=\s[(](.*?)^\s\s[)];/xsm;
  my ($options)  = $code =~ /[@]option_specs\s=\s(?:[(]\s*)?qw[(](.*?)[)]/xsm;

  return {
    file     => $file,
    pod      => $pod,
    commands => [ grep { $_ ne 'default' } sort $commands =~ /^\s+'?([\w-]+)'?\s+=>/xsmg ],
    options  => [ map  { ( split /[|=!:]/xsm )[0] } split q{ }, $options =~ s/\s+/ /xsmgr ],
  };
}

########################################################################
sub section {
########################################################################
  my ( $pod, $level, $name ) = @_;

  my ($text) = $pod =~ /^=head$level\s\Q$name\E\n(.*?)(?=^=head[1-$level]\s|\z)/xsm;

  return $text // q{};
}

########################################################################
sub is_none {
########################################################################
  my ( $list, $name ) = @_;

  local $Test::Builder::Level = $Test::Builder::Level + 1;  ## no critic

  return is( join( q{ }, @{$list} ), q{}, $name );
}

########################################################################
sub help {
########################################################################
  my ($file) = @_;

  local %ENV = %ENV;
  delete @ENV{qw(MODULINO_WRAPPER MODULINO_MODULE_NAME)};
  $ENV{PERL5LIB} = join q{:}, map { abs_path($_) } grep { !ref && -d } @INC;

  open my $fh, '-|', $EXECUTABLE_NAME, $file, 'help'
    or die $OS_ERROR;

  local $RS = undef;

  return scalar <$fh>;
}

########################################################################
subtest 'alr-helper' => sub {
########################################################################
  my $source = source('Amazon::Lambda::Runtime::Builder::Helper');
  my $pod    = section( $source->{pod}, 2, 'Commands' );

  my %documented;
  my $items = 0;

  # a tag says whether it changes anything
  while ( $pod =~ /^=item\sB<([\w-]+)>[^\n]*\n\n([^\n]*)/xsmg ) {
    my ( $name, $text ) = ( $1, $2 );

    $documented{$name} = $text =~ /\A\[(?:read|write|local)\]\s/xsm;
    $items++;
  }

  my %exists = map { $_ => 1 } @{ $source->{commands} };

  ok( $items > 100, 'found the commands' );
  is( $items, scalar keys %documented, 'none is documented twice' );
  is_none( [ grep { !exists $documented{$_} } sort keys %exists ],     'commands without documentation' );
  is_none( [ grep { !$exists{$_} } sort keys %documented ],            'documentation without a command' );
  is_none( [ grep { !$documented{$_} } sort keys %documented ],        'commands without a [read], [write] or [local] tag' );
  is_none( [ grep { $source->{pod} !~ /--$_\b/xsm } @{ $source->{options} } ], 'options without documentation' );

  my $help = help( $source->{file} );
  is_none( [ grep { $help !~ /^\s+$_\b/xsm } sort keys %exists ], 'commands that help does not show' );

  done_testing;
};

########################################################################
subtest 'alr-builder' => sub {
########################################################################
  my $source = source('Amazon::Lambda::Runtime::Builder');
  my $pod    = section( $source->{pod}, 1, 'COMMANDS' );

  my @documented = $pod =~ /^=head2\s([\w-]+)$/xsmg;

  is_deeply( [ sort @documented ], $source->{commands}, 'every command is documented' );

  my $options = section( $source->{pod}, 1, 'OPTIONS' );
  is_none( [ grep { $options !~ /^=item[^\n]*--$_\b/xsm && $options !~ /--no-$_\b/xsm } @{ $source->{options} } ],
    'options without documentation' );

  my $help = help( $source->{file} );
  is_none( [ grep { $help !~ /^\s+(?:[*]\s+)?$_\b/xsm } @{ $source->{commands} } ], 'commands that help does not show' );

  done_testing;
};

########################################################################
subtest 'make' => sub {
########################################################################
  my $pod  = source('Amazon::Lambda::Runtime::Builder')->{pod};
  my $help = read_file("$share/help.mk");
  my $make = join "\n", map { read_file($_) } grep { !/help[.]mk\z/xsm } glob "$share/*.mk";

  my %targets = map { $_ => 1 } $make =~ /^([[:lower:]][[:alnum:]-]*):[^\n]*[#][#]/xsmg;
  is_none( [ grep { $pod !~ /\b$_\b/xsm } sort keys %targets ], 'targets without documentation' );

  my %defaults = map { $_ => 1 } $make =~ /^([[:upper:]][[:upper:]\d_]+)\s*[?]=/xsmg;
  is_none( [ grep { !$INTERNAL{$_} && $pod !~ /\b$_\b/xsm } sort keys %defaults ], 'variables without documentation' );

  # Documented, but nothing reads it
  my %documented = map { $_ => 1 } $help =~ /echo\s"\s\s([[:upper:]][[:upper:]\d_]+)=/xsmg,
    section( $pod, 1, 'MAKEFILE VARIABLES' ) =~ /^=item\sC<([[:upper:]][[:upper:]\d_]+)>/xsmg;

  is_none( [ grep { $_ ne 'AWS_PROFILE' && $make !~ /[\$][(]$_\b/xsm } sort keys %documented ],
    'variables that do nothing' );

  # A misspelled variable is just empty
  my %used = map { $_ => 1 } $make =~ /(?<![\$])[\$][(]([[:upper:]][[:upper:]\d_]+)[)]/xsmg;
  my %known = map { $_ => 1 } $make =~ /^\s*(?:export\s+)?([[:upper:]][[:upper:]\d_]+)\s*[?:]?=/xsmg,
    read_file("$share/lambda-mapping.yml") =~ /env:\s(\w+)/xsmg,
    qw(MAKE MAKECMDGOALS MAKEFILE_LIST CURDIR MODULE_NAME DIST_NAME TARBALL CACHE_BUST SETTINGS);

  is_none( [ grep { !$known{$_} } sort keys %used ], 'variables that are never set' );

  done_testing;
};

########################################################################
subtest 'how to install it' => sub {
########################################################################
  my $builder = $INC{'Amazon/Lambda/Runtime/Builder.pm'};

  my @files = ( $builder, $builder =~ s/[.]pm\z//xsmr . '/Tutorial.pm', grep {-f} glob "$share/*" );

  if ( -e "$share/../GETTING-STARTED.md" ) {
    push @files, "$share/../GETTING-STARTED.md";
  }

  my $found = 0;

  # some of what we need is not on CPAN
  foreach my $file (@files) {
    my $text = read_file($file) =~ s/\\\n\s*/ /xsmgr;

    foreach my $command ( $text
      =~ /\b(cpan(?:m|)[ ][^\n]*?Amazon::Lambda::Runtime::Builder|cpm[ ]install[^\n]*?Amazon::Lambda::Runtime::Builder)/xsmg ) {
      next
        if $command =~ /`/xsm;  # a sentence

      like(
        $command,
        qr{--mirror\shttps://cpan[.]openbedrock[.]net/orepan2\s+--mirror\shttps://cpan[.]metacpan[.]org\s}xsm,
        $file =~ s{.*/}{}xsmr
      );
      ++$found;
    }
  }

  cmp_ok( $found, '>=', 5, 'found the commands' );

  done_testing;
};

########################################################################
subtest 'package names' => sub {
########################################################################
  my $lib = $INC{'Amazon/Lambda/Runtime/Builder.pm'} =~ s{/Amazon/Lambda/Runtime/Builder[.]pm\z}{}xsmr;

  # CPAN finds a module by the name of its package
  foreach my $file ( map { glob "$lib/Amazon/Lambda/Runtime/$_" } qw(Builder.pm Builder/*.pm Builder/Role/*.pm) ) {
    my $name = $file =~ s{\A\Q$lib\E/}{}xsmr =~ s{/}{::}xsmgr =~ s/[.]pm\z//xsmr;
    like( read_file($file), qr/^package\s\Q$name\E;$/xsm, $name );
  }

  done_testing;
};

########################################################################
subtest 'alr-builder runs the targets' => sub {
########################################################################
  my %targets = map { $_ => 1 } map { read_file($_) =~ /^([[:lower:]][\w-]*):/xsmg } glob "$share/*.mk";
  my $names   = join q{|}, map {quotemeta} reverse sort keys %targets;

  my $builder = $INC{'Amazon/Lambda/Runtime/Builder.pm'};

  my %docs = (
    'Builder.pm'  => source('Amazon::Lambda::Runtime::Builder')->{pod},
    'Tutorial.pm' => read_file( $builder =~ s/[.]pm\z//xsmr . '/Tutorial.pm' ),
  );

  foreach my $name ( grep { -e "$share/../$_" } qw(GETTING-STARTED.md README.md) ) {
    $docs{$name} = read_file("$share/../$name");
  }

  foreach my $name ( sort keys %docs ) {
    my $text = $docs{$name};

    is_none( [ grep { !$targets{$_} } $text =~ /alr-builder\s+run\s+([[:lower:]][\w-]*)/xsmg ], "$name: targets that do not exist" );

    # for people who like make
    $text =~ s/^=head2\sIf\syou\sprefer\smake\n.+?(?=^=head)//xsm;
    $text =~ s/^[#]+\sIf\syou\sprefer\smake\n.+?(?=^[#])//xsm;
    $text =~ s/^[*][*]If\syou\sprefer\s`make`.+?(?=^[*][*])//xsm;

    is_none( [ $text =~ /\b(make\s+(?:-f\s+\S+\s+)?(?:$names))\b/xsmg ], "$name: make instead of alr-builder" );
  }

  done_testing;
};

########################################################################
subtest 'lambda.yml' => sub {
########################################################################
  my $file = "$share/../GETTING-STARTED.md";

  plan skip_all => 'not in the distribution'
    if !-e $file;

  my $guide   = read_file($file);
  my $pod     = source('Amazon::Lambda::Runtime::Builder')->{pod};
  my $mapping = read_file("$share/lambda-mapping.yml");

  my ( @missing, @wrong );

  foreach my $entry ( split /^\s+-\s(?=yaml:)/xsm, $mapping ) {
    my ( $path, $name ) = $entry =~ /\Ayaml:\s+(\S+)\n\s+env:\s+(\w+)/xsm
      or next;

    my ($default) = $entry =~ /^\s+default:\s+['"]?(.*?)['"]?$/xsm;
    my ($cell)    = $guide =~ /^[|]\s`\Q$path\E`\s[|]\s`$name`\s[|]\s([^|]*?)\s[|]/xsm;

    if ( !defined $cell || $pod !~ /\b$name\b/xsm ) {
      push @missing, $path;
      next;
    }

    # not a fixed value, such as @FUNCTION_NAME@-role or <queue>-dlq
    next
      if ( $default // q{} ) =~ /[@]/xsm || $cell =~ /</xsm;

    if ( $cell ne ( defined $default ? "`$default`" : '—' ) ) {
      push @wrong, sprintf '%s: %s, not %s', $path, $default // 'no default', $cell;
    }
  }

  is_none( \@wrong, 'defaults that are wrong' );

  is_none( \@missing, 'settings without documentation' );

  my %commands = map { $_ => 1 } $guide =~ /^[|]\s`([\w-]+)`\s[|]/xsmg;
  is_none( [ grep { !$commands{$_} } @{ source('Amazon::Lambda::Runtime::Builder')->{commands} } ], 'commands that are not in the guide' );

  done_testing;
};

done_testing;

1;
