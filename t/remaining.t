use strict;
use warnings;

use Amazon::Lambda::Runtime::Builder;
use English qw(-no_match_vars);
use Test::More;

########################################################################
package Local::Builder;
########################################################################

use parent -norequire, qw(Amazon::Lambda::Runtime::Builder);

sub _route53            { return $_[0]->{route53}; }
sub _ses                { return $_[0]->{ses}; }
sub _s3                 { return $_[0]->{s3}; }
sub get_route53_profile { return $_[0]->{profile}; }

########################################################################
package Local::S3;
########################################################################

sub list_objects_v2 {
  my ( $self, $bucket, %args ) = @_;

  push @{ $self->{calls} }, \%args;

  die $self->{list_error}
    if $self->{list_error};

  return
    if !$self->{files};

  my $start = $args{continuation_token} // 0;
  my @files = grep { $_->{key} =~ /\A\Q@{[ $args{prefix} \/\/ q{} ]}\E/xsm } @{ $self->{files} };
  my @page  = grep {defined} @files[ $start .. $start + 999 ];
  my $more  = @files > $start + 1000;

  return { objects => \@page, is_truncated => $more, next_continuation_token => $more ? $start + 1000 : undef };
}

sub get_bucket_lifecycle_configuration {
  my ($self) = @_;

  die $self->{lifecycle_error}
    if $self->{lifecycle_error};

  return $self->{rules} ? { Rules => $self->{rules} } : undef;
}

########################################################################
package Local::SES;
########################################################################

sub DescribeActiveReceiptRuleSet {
  my ($self) = @_;

  die $self->{error}
    if $self->{error};

  return { Metadata => { Name => 'inbound' }, Rules => $self->{rules} };
}

########################################################################
package Local::Route53;
########################################################################

# Two records in each page, in the order that Route 53 uses
sub ListHostedZonesByName { return { HostedZones => [ { Id => '/hostedzone/Z1', Name => 'example.com.' } ] }; }

sub ListResourceRecordSets {
  my ( $self, $request ) = @_;

  my $order = sub { return join q{.}, reverse split /[.]/xsm, shift =~ s/[.]\z//xsmr; };

  my $from = $order->( $request->{StartRecordName} ) . q{ } . ( $request->{StartRecordType} // q{} );

  my @records = sort { $a->[0] cmp $b->[0] } map { [ $order->( $_->{Name} ) . " $_->{Type}", $_ ] } @{ $self->{records} };
  @records = grep { $_->[0] ge $from } @records;

  my %rsp = ( ResourceRecordSets => [ map { $_->[1] } grep {defined} @records[ 0, 1 ] ], IsTruncated => 'false' );

  if ( @records > 2 ) {
    %rsp = ( %rsp, IsTruncated => 'true', NextRecordName => $records[2]->[1]->{Name}, NextRecordType => $records[2]->[1]->{Type} );
  }

  return \%rsp;
}

########################################################################
package main;
########################################################################

local %ENV = (
  %ENV,
  TRIGGER_TYPE   => 'ses-s3',
  BUCKET_NAME    => 'mail',
  KEY_PREFIX     => 'incoming/',
  REGION         => 'us-east-1',
  SES_RECIPIENTS => 'help@example.com, info@example.com',
);
delete @ENV{qw(ROUTE53_PROFILE EXPIRE_DAYS)};

########################################################################
sub file {
########################################################################
  my ( $key, $size, $date ) = @_;

  return { key => $key, size => $size, last_modified => "${date}T10:00:00.000Z" };
}

########################################################################
sub record {
########################################################################
  my ( $name, $type, @values ) = @_;

  return { Name => "$name.", Type => $type, ResourceRecords => [ map { { Value => $_ } } @values ] };
}

########################################################################
sub rule {
########################################################################
  my ( $name, @recipients ) = @_;

  return { Name => $name, Enabled => 'true', Recipients => \@recipients };
}

########################################################################
sub report {
########################################################################
  my (%with) = @_;

  my $builder = bless {
    s3      => bless( $with{s3}      // {}, 'Local::S3' ),
    ses     => bless( $with{ses}     // { rules => [] }, 'Local::SES' ),
    route53 => bless( $with{route53} // { records => [] }, 'Local::Route53' ),
    profile => $with{profile},
    },
    'Local::Builder';

  my $output = q{};

  open my $fh, '>', \$output
    or die $OS_ERROR;

  my $stdout = select $fh;
  $builder->_render_remaining_resources( $with{title} );
  select $stdout;

  return $output;
}

my @records = (
  record( 'example.com',              MX    => '10 inbound-smtp.us-east-1.amazonaws.com' ),
  record( 'example.com',              TXT   => '"google-site-verification=x"', '"v=spf1 include:amazonses.com ~all"' ),
  record( 'example.com',              NS    => 'ns-1.awsdns-1.com.' ),
  record( '_dmarc.example.com',       TXT   => '"v=DMARC1; p=none"' ),
  record( 'abc._domainkey.example.com', CNAME => 'abc.dkim.amazonses.com' ),
  record( 'bounce.example.com',       MX    => '10 feedback-smtp.us-east-1.amazonses.com' ),
  record( 'bounce.example.com',       TXT   => '"v=spf1 include:amazonses.com ~all"' ),
  record( 'sales.example.com',        MX    => '1 smtp.google.com' ),
  record( '_dmarc.sales.example.com', TXT   => '"v=DMARC1; p=none"' ),
  record( 'www.example.com',          CNAME => 'example.net' ),
  record( 'notexample.com',           MX    => '1 wrong.example.net' ),
);

my @mail = (
  file( 'incoming/AMAZON_SES_SETUP_NOTIFICATION', 500, '2026-12-25' ),
  file( 'incoming/a',                             1_500_000, '2026-12-27' ),
  file( 'incoming/b',                             1000, '2026-12-26' ),
  file( 'elsewhere/c',                            1000, '2026-12-30' ),
);

my @days = ( { Status => 'Enabled', Filter => { Prefix => 'incoming/' }, Expiration => { Days => 30 } } );

########################################################################
subtest 'everything' => sub {
########################################################################
  my $output = report(
    s3      => { files   => \@mail, rules => \@days },
    ses     => { rules   => [ rule( 'other', 'else.com' ), { %{ rule( 'off', 'example.com' ) }, Enabled => 'false' } ] },
    route53 => { records => \@records },
    profile => 'dns',
  );

  is( $output, <<'END_OF_TEXT', 'report' );

Resources Remaining

  Bucket   mail
           2 messages and the SES setup notification under incoming/ (1.4 MB), newest 2026-12-27
           Deleted 30 days after they arrive

  SES      Rule set inbound
           Rules: other, off

  DNS      example.com

           Receiving mail
             MX     (domain)  inbound-smtp.us-east-1.amazonaws.com
             Not needed if you no longer want to receive mail on this domain.
             To delete it:
               alr-helper --route53-profile dns delete-dns-record example.com MX

           Sending mail
             TXT    (domain)        SPF
             TXT    _dmarc          DMARC
             CNAME  abc._domainkey  DKIM
             MX     bounce          SES MAIL FROM
             TXT    bounce          SPF
             Keep these if you send mail from this domain.
END_OF_TEXT

  done_testing;
};

########################################################################
subtest 'MX record' => sub {
########################################################################
  my $route53 = { records => \@records };

  my %used = (
    'an address'         => rule( 'new', 'Sales@Example.com' ),
    'the domain'         => rule( 'new', 'example.com' ),
    'every domain'       => rule('new'),
  );

  foreach my $name ( sort keys %used ) {
    my $output = report( ses => { rules => [ $used{$name} ] }, route53 => $route53 );
    like( $output, qr/Still\sused\sby\sSES\srule\snew$/xsm, "rule for $name" );
    unlike( $output, qr/delete-dns-record/xsm, 'no command to delete it' );
  }

  my $output = report( ses => { rules => [ rule( 'new', '.example.com', 'notexample.com' ) ] }, route53 => $route53 );
  like( $output, qr/delete-dns-record/xsm, 'a rule for subdomains or a similar name does not use it' );

  $output = report( ses => { error => "AccessDenied at x.pl line 3.\n" }, route53 => $route53 );
  like( $output, qr/SES\s+Rule\sset\snot\schecked:\sAccessDenied$/xsm, 'SES cannot be read' );
  like( $output, qr/Not\schecked\swhether\san\sSES\srule\sstill\suses\sit/xsm, 'so we do not know' );
  unlike( $output, qr/delete-dns-record/xsm, 'and do not suggest deleting it' );

  $output = report( route53 => { records => [ record( 'example.com', MX => '1 smtp.google.com' ) ] } );
  like( $output, qr/smtp[.]google[.]com\n\s+This\sproject\sdoes\snot\suse\sit/xsm, 'mail goes somewhere else' );
  unlike( $output, qr/delete-dns-record|Sending/xsm, 'nothing to delete' );

  $output = report( route53 =>
      { records => [ record( 'example.com', MX => '10 inbound-smtp.us-east-1.amazonaws.com.', '20 mx.example.net.' ) ] } );
  like( $output, qr/also\ssends\smail\sto\smx[.]example[.]net/xsm, 'two servers' );
  unlike( $output, qr/delete-dns-record/xsm, 'may still be needed' );

  $output = report( route53 => { records => [ record( 'example.com', A => '192.0.2.1' ) ] } );
  unlike( $output, qr/DNS/xsm, 'no mail records' );

  {
    local $ENV{SES_RECIPIENTS} = 'help@away.org';
    like( report(), qr/DNS\s+away[.]org\n\s+Not\schecked:\sthere\sis\sno\spublic/xsm, 'not in Route 53' );
  }

  done_testing;
};

########################################################################
subtest 'bucket' => sub {
########################################################################
  local @ENV{qw(TRIGGER_TYPE KEY_PREFIX)} = ( 's3-direct', q{} );

  my $many = sub {
    return { files => [ map { file( "f$_", 1, '2026-12-01' ) } 1 .. $_[0] ] };
  };

  my $s3 = $many->(2500);
  like( report( s3 => $s3 ), qr/2,500\sfiles\sin\sthe\sbucket\s[(]2[.]4\sKB[)],\snewest\s2026-12-01\n\s+Kept\suntil/xsm, 'pages' );
  is( scalar @{ $s3->{calls} }, 3, 'three pages' );

  $s3 = $many->(10_000);
  like( report( s3 => $s3 ), qr/10,000\sfiles\sin/xsm, 'exactly the limit' );

  $s3 = $many->(10_001);
  my $output = report( s3 => $s3 );
  like( $output, qr/10,000[+]\sfiles\sin\sthe\sbucket$/xsm, 'stops counting, and does not guess the size' );
  is( scalar @{ $s3->{calls} }, 10, 'ten pages' );

  like( report( s3 => $many->(1) ), qr/1\sfile\sin\sthe\sbucket\s[(]1\sbyte[)]/xsm, 'one' );
  like( report( s3 => $many->(0) ), qr/No\sfiles\sin\sthe\sbucket$/xsm, 'empty' );
  like( report(), qr/mail\sdoes\snot\sexist$/xsm, 'no bucket' );
  like( report( s3 => { list_error => "list_objects_v2 failed: HTTP 403 at x.pl line 9.\n" } ),
    qr/Files\snot\scounted:\slist_objects_v2\sfailed:\sHTTP\s403$/xsm, 'not allowed' );
  unlike( report(), qr/SES|DNS/xsm, 'only the bucket' );

  done_testing;
};

########################################################################
subtest 'retention' => sub {
########################################################################
  my $rule = sub {
    my ( $days, %rule ) = @_;
    return { Status => 'Enabled', Expiration => { Days => $days }, %rule };
  };

  my %expected = (
    'no rules'         => [ [], qr/Kept\suntil\syou\sdelete\sthem$/xsm ],
    'one day'          => [ [ $rule->( 1, Filter => { Prefix => 'incoming/' } ) ], qr/Deleted\s1\sday\safter/xsm ],
    'whole bucket'     => [ [ $rule->( 7, Filter => {} ) ], qr/Deleted\s7\sdays\safter\sthey\sarrive$/xsm ],
    'old style'        => [ [ $rule->( 8, Prefix => 'in' ) ], qr/Deleted\s8\sdays\safter\sthey\sarrive$/xsm ],
    'the first to act' => [ [ $rule->(90), $rule->(9) ], qr/Deleted\s9\sdays\safter\sthey\sarrive$/xsm ],
    'off'              => [ [ $rule->( 7, Status => 'Disabled' ) ], qr/Kept\suntil\syou\sdelete\sthem$/xsm ],
    'another prefix'   => [ [ $rule->( 7, Filter => { Prefix => 'logs/' } ) ], qr/Kept\suntil\syou\sdelete\sthem$/xsm ],
    'storage class'    => [ [ $rule->( 7, Expiration => undef ) ], qr/Kept\suntil\syou\sdelete\sthem$/xsm ],
    'some of them'     => [ [ $rule->( 7, Filter => { Prefix => 'incoming/spam/' } ) ], qr/Kept\suntil.*but\sanother/xsm ],
    'with a tag'       => [ [ $rule->( 7, Filter => { And => { Prefix => 'incoming/', Tags => [] } } ), @days ], qr/Deleted\s30.*but\sanother/xsm ],
  );

  foreach my $name ( sort keys %expected ) {
    my ( $rules, $text ) = @{ $expected{$name} };
    like( report( s3 => { files => \@mail, rules => $rules } ), $text, $name );
  }

  like( report( s3 => { files => \@mail, lifecycle_error => "x failed: HTTP 403 at x.pl line 9.\n" } ),
    qr/2\smessages.*Retention\snot\schecked:\sx\sfailed/xsm, 'not allowed' );

  done_testing;
};

########################################################################
subtest 'other triggers' => sub {
########################################################################
  local $ENV{TRIGGER_TYPE} = 'sqs';
  is( report(), q{}, 'nothing remains' );

  local @ENV{qw(TRIGGER_TYPE TOPIC_NAME)} = qw(sns orders);
  is( report( title => 'Later' ), "\nLater\n\n  Topic    orders\n", 'topic, and another title' );

  done_testing;
};

done_testing;

1;
