use strict;
use warnings;

use Amazon::Lambda::Runtime::Builder::Helper;
use English qw(-no_match_vars);
use File::Temp qw(tempdir);
use Test::More;

########################################################################
package Local::Route53;
########################################################################

# Like AWS, returns the zones that sort after the name, not only a match.
sub ListHostedZonesByName { return { HostedZones => $_[0]->{zones} }; }

sub ListResourceRecordSets {
  my ( $self, $request ) = @_;

  $self->{zone_id} = $request->{HostedZoneId};

  return { ResourceRecordSets => $self->{records} };
}

sub ChangeResourceRecordSets {
  my ( $self, $request ) = @_;

  die "already exists\n"
    if $self->{fail};

  $self->{zone_id} = $request->{HostedZoneId};
  $self->{change}  = $request->{ChangeBatch}->{Changes}->[0];

  return { ChangeInfo => { Status => 'PENDING' } };
}

########################################################################
package Local::Helper;
########################################################################

use parent -norequire, qw(Amazon::Lambda::Runtime::Builder::Helper);
use English qw(-no_match_vars);

sub get_args        { return @{ $_[0]->{args} }; }
sub get_region      { return 'us-west-2'; }
sub get_report_step { return $_[0]->{report_step}; }
sub command         { return 'test-command'; }
sub cmd_report_step { return $_[0]->{reported} = $_[3]; }
sub _route53        { return $_[0]->{route53}; }

sub _handle_response {
  my ( $self, $response ) = @_;

  die $EVAL_ERROR
    if $EVAL_ERROR;

  return $response;
}

########################################################################
package main;
########################################################################

my $PUBLIC = { Id => '/hostedzone/ZPUBLIC', Name => 'example.com.', Config => { PrivateZone => 0 } };
my $SES    = '10 inbound-smtp.us-west-2.amazonaws.com';

########################################################################
sub helper {
########################################################################
  my (%args) = @_;

  return bless { route53 => bless( { zones => [$PUBLIC], records => [], %args }, 'Local::Route53' ) }, 'Local::Helper';
}

########################################################################
sub run {
########################################################################
  my ( $helper, $method, @args ) = @_;

  $helper->{args} = \@args;

  return $helper->$method;
}

########################################################################
sub record {
########################################################################
  my ( $name, $type, @values ) = @_;

  return { Name => $name, Type => $type, TTL => 300, ResourceRecords => [ map { { Value => $_ } } @values ] };
}

########################################################################
subtest 'find the zone' => sub {
########################################################################
  my @wrong = (
    { Id => '/hostedzone/ZMAP',     Name => 'example.com.', LinkedService => { ServicePrincipal => 'servicediscovery.amazonaws.com' } },
    { Id => '/hostedzone/ZPRIVATE', Name => 'example.com.', Config        => { PrivateZone      => 1 } },
    { Id => '/hostedzone/ZOTHER',   Name => 'example.net.' },
  );

  my $helper = helper( zones => [ @wrong, $PUBLIC ] );

  foreach my $name (qw(example.com example.com. Example.COM www.example.com _dmarc.a.b.example.com)) {
    is_deeply( run( $helper, 'cmd_route53_get_hosted_zone', $name ), { Id => 'ZPUBLIC', Name => 'example.com.' }, $name );
  }

  foreach my $name (qw(notexample.com example.org com)) {
    eval { run( $helper, 'cmd_route53_get_hosted_zone', $name ); };
    like( $EVAL_ERROR, qr/no\spublic\sRoute\s53\szone/xsm, "no zone for $name" );
  }

  eval { run( helper( zones => \@wrong ), 'cmd_route53_get_hosted_zone', 'example.com' ); };
  like( $EVAL_ERROR, qr/no\spublic\sRoute\s53\szone/xsm, 'never a zone that you cannot change' );

  my $child = { Id => '/hostedzone/ZCHILD', Name => 'mail.example.com.' };
  is( run( helper( zones => [ $PUBLIC, $child ] ), 'cmd_route53_get_hosted_zone', 'a.mail.example.com' )->{Id}, 'ZCHILD', 'closest zone' );

  $helper = helper( zones => [ $PUBLIC, { %{$PUBLIC}, Id => '/hostedzone/ZSECOND' } ] );
  eval { run( $helper, 'cmd_route53_get_hosted_zone', 'example.com' ); };
  like( $EVAL_ERROR, qr/2\spublic\szones.*ZPUBLIC,\sZSECOND/xsm, 'never guess' );

  run( $helper, 'cmd_route53_create_dns_record', qw(example.com A 192.0.2.1 zone:ZSECOND) );
  is( $helper->{route53}->{zone_id}, 'ZSECOND', 'choose the zone' );

  done_testing;
};

########################################################################
subtest 'create a record' => sub {
########################################################################
  my $helper = helper();
  run( $helper, 'cmd_route53_create_dns_record', qw(www.example.com a 192.0.2.1 192.0.2.2 ttl:60) );

  is( $helper->{route53}->{change}->{Action}, 'CREATE', 'never replaces a record' );
  is_deeply(
    $helper->{route53}->{change}->{ResourceRecordSet},
    { %{ record( 'www.example.com', 'A', '192.0.2.1', '192.0.2.2' ) }, TTL => 60 }, 'record'
  );

  my %text = (
    'v=DMARC1; p=none'     => '"v=DMARC1; p=none"',
    '"already quoted"'     => '"already quoted"',
    'say "hi" \\'          => '"say \"hi\" \\\\"',
    'v=DMARC1; rua=mailto:x@example.com' => '"v=DMARC1; rua=mailto:x@example.com"',
    'x' x 300              => sprintf( '"%s" "%s"', 'x' x 255, 'x' x 45 ),
  );

  foreach my $value ( sort keys %text ) {
    run( $helper, 'cmd_route53_create_dns_record', 'example.com', 'TXT', $value );
    is( $helper->{route53}->{change}->{ResourceRecordSet}->{ResourceRecords}->[0]->{Value}, $text{$value}, substr $value, 0, 40 );
  }

  my $dir = tempdir( CLEANUP => 1 );
  open my $fh, '>', "$dir/record.json"
    or die $OS_ERROR;
  print {$fh} '{"Name":"example.com","Type":"A","AliasTarget":{"DNSName":"x.cloudfront.net"}}';
  close $fh;

  run( $helper, 'cmd_route53_create_dns_record', "file://$dir/record.json" );
  is( $helper->{route53}->{change}->{ResourceRecordSet}->{AliasTarget}->{DNSName}, 'x.cloudfront.net', 'anything else from a file' );

  foreach my $args ( [], ['example.com'], [qw(example.com A)], [qw(example.com A 192.0.2.1 ttl:soon)] ) {
    $helper = helper();
    ok( !eval { run( $helper, 'cmd_route53_create_dns_record', @{$args} ); 1 } && !$helper->{route53}->{change}, "rejected: @{$args}" );
  }

  ok( !eval { run( helper( fail => 1 ), 'cmd_route53_create_dns_record', qw(example.com A 192.0.2.1) ); 1 }, 'errors are reported' );

  done_testing;
};

########################################################################
subtest 'get and delete a record' => sub {
########################################################################
  my $mx       = record( 'example.com.', 'MX', '10 mail.example.com' );
  my $wildcard = record( '\052.example.com.', 'A', '192.0.2.1' );
  my @others   = ( record( 'example.com.', 'NS', 'ns.' ), record( 'www.example.com.', 'MX', '10 x.' ) );

  my $helper = helper( records => [ $mx, $wildcard, @others ] );
  is_deeply( run( $helper, 'cmd_route53_get_dns_record', qw(Example.com mx) ), [$mx], 'only an exact match' );
  is_deeply( run( $helper, 'cmd_route53_get_dns_record', qw(*.example.com A) ), [$wildcard], 'wildcard' );
  is( run( $helper, 'cmd_route53_get_dns_record', qw(example.com TXT) ), q{}, 'none' );

  is_deeply( run( $helper, 'cmd_route53_delete_dns_record', qw(example.com MX) ), $mx, 'shows what was deleted' );
  is_deeply( $helper->{route53}->{change}, { Action => 'DELETE', ResourceRecordSet => $mx }, 'deleted exactly that' );

  $helper = helper( records => \@others );
  $helper->{report_step} = 'x';
  run( $helper, 'cmd_route53_delete_dns_record', qw(example.com MX) );
  is( $helper->{reported}, 'not-found', 'a missing record is not a failure' );
  ok( !$helper->{route53}->{change}, 'and nothing is changed' );

  $helper = helper( records => [ { %{$mx}, SetIdentifier => 'a' }, { %{$mx}, SetIdentifier => 'b' } ] );
  eval { run( $helper, 'cmd_route53_delete_dns_record', qw(example.com MX) ); };
  like( $EVAL_ERROR, qr/not\sdeleting/xsm, 'never guess which' );
  ok( !$helper->{route53}->{change}, 'and nothing is changed' );

  done_testing;
};

########################################################################
subtest 'MX record' => sub {
########################################################################
  my $helper = helper();
  run( $helper, 'cmd_route53_create_mx_record', 'example.com' );
  is_deeply( $helper->{route53}->{change}, { Action => 'CREATE', ResourceRecordSet => record( 'example.com', 'MX', $SES ) },
    'SES in this region' );

  $helper = helper( records => [ record( 'example.com.', 'MX', "$SES." ) ] );
  run( $helper, 'cmd_route53_create_mx_record', 'example.com' );
  ok( !$helper->{route53}->{change}, 'already done is not an error' );

  foreach my $servers ( ['1 smtp.google.com'], [ $SES, '20 backup.example.com' ], ['10 inbound-smtp.us-east-1.amazonaws.com'] ) {
    $helper = helper( records => [ record( 'example.com.', 'MX', @{$servers} ) ] );
    eval { run( $helper, 'cmd_route53_create_mx_record', 'example.com' ); };
    like( $EVAL_ERROR, qr/already\sreceives\smail\sat\s\Q$servers->[0]\E/xsm, "kept: @{$servers}" );
    ok( !$helper->{route53}->{change}, 'and nothing is changed' );
  }

  done_testing;
};

done_testing;

1;
