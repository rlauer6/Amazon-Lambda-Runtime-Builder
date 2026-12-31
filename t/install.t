use strict;
use warnings;

use Amazon::Lambda::Runtime::Builder;
use Cwd qw(abs_path);
use English qw(-no_match_vars);
use File::Basename qw(dirname);
use File::Find;
use File::Temp qw(tempdir);
use JSON::PP qw(decode_json);
use Test::More;
use YAML::Tiny;

# Use the distribution under test, never an older installed share directory.
my $share = abs_path( dirname(__FILE__) . '/../share' );
my $dir   = tempdir( CLEANUP => 1 );

no warnings qw(redefine once);
*Amazon::Lambda::Runtime::Builder::dist_dir = sub { return $share; };

require Amazon::Lambda::Runtime::Builder::Policies;
*Amazon::Lambda::Runtime::Builder::Policies::dist_file = sub { return "$share/$_[1]"; };

my %EVENTS = (
  'alb'         => 'ALB',
  'eventbridge' => 'EventBridge',
  's3-direct'   => 'S3',
  's3-sqs'      => 'SQS',
  'ses-s3'      => 'S3',
  'sns'         => 'SNS',
  'sqs'         => 'SQS',
);

########################################################################
# Each run is a new process, like the command
########################################################################
sub install {
########################################################################
  my ( $input, @args ) = @_;

  open my $fh, '>', "$dir/input"
    or die $OS_ERROR;

  print {$fh} $input;
  close $fh;

  my $pid = open my $in, '-|'
    // die $OS_ERROR;

  if ( !$pid ) {
    chdir $dir;
    open STDIN,  '<',  "$dir/input" or die $OS_ERROR;
    open STDERR, '>&', \*STDOUT     or die $OS_ERROR;

    local @ARGV = ( @args[ 0 .. $#args ] );
    my $rc = eval { Amazon::Lambda::Runtime::Builder->main; };

    print $EVAL_ERROR ? "died: $EVAL_ERROR" : "\nrc=$rc\n";
    exit 0;
  }

  my $output = do { local $RS = undef; <$in> };
  close $in;

  return $output;
}

########################################################################
sub files {
########################################################################
  my ($root) = @_;

  my @files;

  find( sub { push @files, $File::Find::name =~ s{\A\Q$root\E/}{}xsmr if -f }, $root );

  return [ sort @files ];
}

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
sub tree {
########################################################################
  my ($output) = @_;

  my ($tree) = $output =~ /^([\w-]+\n[|`]--.*?\n)\n/xsm;

  return $tree;
}

########################################################################
sub append {
########################################################################
  my ( $file, $text ) = @_;

  open my $fh, '>>', $file
    or die "$file: $OS_ERROR";

  print {$fh} $text;

  return close $fh;
}

########################################################################
# Send the sample event to a generated project with the real runtime
########################################################################
sub invoke {
########################################################################
  my ( $root, $module, $event ) = @_;

  my $pid = open my $in, '-|'
    // die $OS_ERROR;

  if ( !$pid ) {
    open STDERR, '>&', \*STDOUT or die $OS_ERROR;
    unshift @INC, "$root/lib";

    # as plambda.pl does
    local @ENV{qw(_HANDLER AWS_LAMBDA_RUNTIME_API)} = ( "$module.handler", 'localhost:1' );

    my $result = eval {
      require( ( $module =~ s{::}{/}xsmgr ) . '.pm' );
      return $module->new->handler( $event, {} );
    };

    print $EVAL_ERROR ? "died: $EVAL_ERROR" : 'result=' . ( ref $result || $result // 'undef' ) . "\n";
    exit 0;
  }

  my $output = do { local $RS = undef; <$in> };
  close $in;

  return $output;
}

my $HAVE_RUNTIME = eval { require Amazon::Lambda::Runtime; require Amazon::Lambda::Runtime::Event::ALB; 1 };

# The tests replace subs of these. If the handler loaded them, it would undo that.
my $HAVE_S3 = eval { require Amazon::S3::Lite; require Amazon::Credentials; 1 };

########################################################################
subtest 'manifest' => sub {
########################################################################
  my $manifest = decode_json( read_file("$share/MANIFEST.json") );
  my $policies = decode_json( read_file("$share/policies.json") );

  is_deeply( [ sort keys %{ $manifest->{events} } ], [ sort keys %{ $policies->{trigger_type_map} } ], 'every trigger' );

  done_testing;
};

########################################################################
foreach my $type ( sort keys %EVENTS ) {
########################################################################
  subtest $type => sub {
    my $app    = 'App' . $EVENTS{$type} . ( $type =~ tr/a-z0-9//cdr );
    my $class  = $EVENTS{$type};
    my $root   = "$dir/$app-Lambda-Handler";
    my $output = install( "y\n", 'install', $app, $type );

    like( $output, qr/^rc=0$/xsm, 'installed' ) or diag $output;
    is( scalar( () = tree($output) =~ /[.](?:pm|yml|builder|mk)$|\spolicies$/xsmg ), 6, 'shows them all, as new' ) or diag $output;

    is_deeply(
      files($root),
      [ sort 'Makefile.builder',
        'lambda.yml',
        "lib/$app/Lambda/Handler.pm",
        "lib/$app/Lambda/Handler/Event/$EVENTS{$type}.pm",
        'policies', 'project.mk',
      ],
      'only the files for this trigger'
    );

    foreach my $file ( grep {/[.](?:pm|yml)\z/xsm} @{ files($root) } ) {
      unlike( read_file("$root/$file"), qr/^our\s\$VERSION\s=\s(?!'1[.]0[.]0';)/xsm, "$file has a version that any tool can use" );

      my @left = read_file("$root/$file") =~ /([@]\w+[@])/xsmg;
      is_deeply( \@left, [], "$file is filled in" );
    }

    my $config = eval { YAML::Tiny->read("$root/lambda.yml")->[0] };
    is( $config->{trigger}->{type}, $type, 'lambda.yml can be read' );
    is( $config->{image}->{handler}, "${app}::Lambda::Handler", 'handler' );

    unlike( read_file("$root/lib/$app/Lambda/Handler.pm"), qr/streaming/xsm, 'no streaming example' );
    like( $output, qr{Put\syour\scode\sin\son_\w+\sin\slib/$app/Lambda/Handler/Event/${class}[.]pm}xsm, 'next steps' );

    my ($method) = $output =~ /code\sin\s(on_\w+)/xsm;
    like( read_file("$root/lib/$app/Lambda/Handler/Event/$EVENTS{$type}.pm"), qr/^sub\s$method\s/xsm, "$method is there" );

    SKIP: {
      skip 'needs Amazon::Lambda::Runtime and Amazon::S3::Lite', 1
        if !$HAVE_RUNTIME || ( $EVENTS{$type} eq 'S3' && !$HAVE_S3 );

      my $event = decode_json( read_file("$share/payload-$type.json") );

      if ( $EVENTS{$type} eq 'S3' ) {
        no warnings 'once';
        *Amazon::S3::Lite::new        = sub { return bless {}, shift; };
        *Amazon::S3::Lite::get_object = sub { return { content => 'hello' }; };
        *Amazon::Credentials::new     = sub { return bless {}, shift; };
      }

      my $result = invoke( $root, "${app}::Lambda::Handler", $event );
      unlike( $result, qr/died:|Can't\slocate|result=CODE/xsm, 'runs' ) or diag $result;
      like( $result, qr/result=/xsm, 'has a result' );

      last SKIP
        if $type ne 'alb';

      my %status;

      foreach my $request ( [ GET => '/health' ], [ POST => '/health' ], [ GET => '/100%n%s' ] ) {
        @{$event}{qw(httpMethod path)} = @{$request};

        my ($json) = invoke( $root, "${app}::Lambda::Handler", $event ) =~ /result=(.*)/xsm;
        my $rsp = eval { decode_json($json) } // {};

        $status{"@{$request}"} = $rsp->{statusCode};
        is( ref( eval { decode_json( $rsp->{body} ) } ), 'HASH', "@{$request} has a JSON body" );
      }

      is_deeply( \%status, { 'GET /health' => 200, 'POST /health' => 405, 'GET /100%n%s' => 404 }, 'ALB responses' );
    }

    done_testing;
  };
}

########################################################################
subtest 'read the file from S3' => sub {
########################################################################
  plan skip_all => 'needs Amazon::Lambda::Runtime and Amazon::S3::Lite'
    if !$HAVE_RUNTIME || !$HAVE_S3;

  install( "y\n", qw(install Read s3-direct) );

  my $response = { content => 'hello' };

  no warnings 'once';
  local *Amazon::S3::Lite::new        = sub { return bless {}, shift; };
  local *Amazon::Credentials::new     = sub { return bless {}, shift; };
  local *Amazon::S3::Lite::get_object = sub { print "get=$_[2]\n"; return ref $response ? $response : die "$response\n"; };

  my $read = sub {
    my ( $name, $key ) = @_;

    my $record = { eventSource => 'aws:s3', eventName => $name, s3 => { bucket => { name => 'files' }, object => { key => $key } } };

    return invoke( "$dir/Read-Lambda-Handler", 'Read::Lambda::Handler', { Records => [$record] } );
  };

  my $output = $read->( 'ObjectCreated:Put', 'in/my+report%2B1.pdf' );
  like( $output, qr/^get=in\/my\sreport[+]1[.]pdf$/xsm, 'the real name' );
  like( $output, qr/^result=/xsm,                        'success' );

  # Lambda has to know that the file was not read
  $response = 'get_object failed: HTTP 403 Forbidden';
  like(
    $read->( 'ObjectCreated:Put', 'my+report.pdf' ),
    qr/^died:\sfailed\sto\sread\ss3:\/\/files\/my\sreport[.]pdf:\sget_object\sfailed:\sHTTP\s403/xsm,
    'refused'
  );

  *Amazon::S3::Lite::get_object = sub { return; };
  like( $read->( 'ObjectCreated:Put', 'a.pdf' ), qr/^died:.*a[.]pdf:\snot\sfound$/xsm, 'not found' );

  $output = $read->( 'ObjectRemoved:Delete', 'a.pdf' );
  like( $output, qr/^result=/xsm, 'a deleted file is not read' ) or diag $output;

  done_testing;
};

########################################################################
subtest 'ALB query' => sub {
########################################################################
  plan skip_all => 'needs Amazon::Lambda::Runtime'
    if !$HAVE_RUNTIME;

  install( "y\n", qw(install Query alb) );

  require "$dir/Query-Lambda-Handler/lib/Query/Lambda/Handler/Event/ALB.pm";

  my $params = sub { return Query::Lambda::Handler::Event::ALB::_query_params( {@_} ); };

  is_deeply(
    $params->( queryStringParameters => { 'caf%C3%A9' => '%E2%98%BA+a%2Bb', plain => 'x', empty => undef } ),
    { "caf\x{e9}" => "\x{263a} a+b", plain => 'x', empty => q{} },
    'decoded as UTF-8'
  );

  is_deeply( $params->( multiValueQueryStringParameters => { a => [qw(1 %C3%A9)] } ), { a => "\x{e9}" }, 'the last value' );
  is_deeply( $params->(), {}, 'none' );

  done_testing;
};

########################################################################
subtest 'your files are safe' => sub {
########################################################################
  my $root = "$dir/Safe-Lambda-Handler";

  my $output = install( "n\n", qw(install Safe s3-direct) );
  ok( !-e $root, 'nothing is written if you say no' );

  install( "y\n", qw(install Safe s3-direct) );

  my @mine = qw(lambda.yml policies lib/Safe/Lambda/Handler.pm lib/Safe/Lambda/Handler/Event/S3.pm project.mk);

  foreach my $file (@mine) {
    append( "$root/$file", "# mine\n" );
  }

  $output = install( "y\n", qw(install Safe sqs) );

  foreach my $file (@mine) {
    like( read_file("$root/$file"), qr/^[#]\smine$/xsm, "$file is not replaced" );
  }

  ok( -e "$root/lib/Safe/Lambda/Handler/Event/SQS.pm", 'the new event class is added' );
  like( $output, qr/register_event_handler\(\s\$EVENT_SQS\s=>\s'Safe::Lambda::Handler::Event::SQS'\s\);/xsm, 'line to add' );

  is( tree($output), <<'END_OF_TREE', 'every file is shown' );
Safe-Lambda-Handler
|-- Makefile.builder (replaced)
|-- lambda.yml (kept)
|-- lib
|   `-- Safe
|       `-- Lambda
|           |-- Handler
|           |   `-- Event
|           |       `-- SQS.pm
|           `-- Handler.pm (kept)
|-- policies (kept)
`-- project.mk (kept)
END_OF_TREE

  like( $output, qr/^Use\s--force/xsm, 'how to replace them' );

  $output = install( q{}, qw(--force install Safe sqs) );
  like( tree($output), qr/--\sHandler[.]pm\s[(]replaced[)]$/xsm, 'shows what was replaced' );
  unlike( $output, qr/^Use\s--force/xsm, 'nothing to replace' );
  unlike( read_file("$root/lib/Safe/Lambda/Handler.pm"), qr/^[#]\smine$/xsm, '--force replaces them' );
  is( YAML::Tiny->read("$root/lambda.yml")->[0]->{trigger}->{type}, 'sqs', 'and changes the trigger' );

  done_testing;
};

########################################################################
subtest 'options' => sub {
########################################################################
  my $output = install( "y\n", qw(install --streaming --install-dir), "$dir/anywhere", 'Stream' );
  like( $output, qr/^rc=0$/xsm, 'any directory' ) or diag $output;

  my $handler = read_file("$dir/anywhere/lib/Stream/Lambda/Handler.pm");
  like( $handler, qr/writer->write/xsm, 'streaming example' );

  SKIP: {
    skip 'needs Amazon::Lambda::Runtime', 2
      if !$HAVE_RUNTIME;

    like( invoke( "$dir/anywhere", 'Stream::Lambda::Handler', { requestContext => { http => { method => 'GET' } } } ),
      qr/result=CODE/xsm, 'streams for a Function URL' );

    unlike( invoke( "$dir/anywhere", 'Stream::Lambda::Handler', decode_json( read_file("$share/payload-alb.json") ) ),
      qr/result=CODE/xsm, 'but not for an ALB' );
  }

  like( install( "y\n", qw(install Bad kafka) ), qr/invalid\strigger\stype.*alb,eventbridge/xsm, 'unknown trigger' );
  like( install( "y\n", qw(install Bad sqs s3:write) ), qr/invalid\spermission/xsm, 'bad permission' );
  ok( !-e "$dir/Bad-Lambda-Handler", 'nothing written after an error' );

  done_testing;
};

done_testing;

1;
