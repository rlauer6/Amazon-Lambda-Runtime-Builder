use strict;
use warnings;

use Cwd qw(abs_path);
use English qw(-no_match_vars);
use File::Path qw(make_path);
use File::ShareDir qw(dist_dir);
use File::Temp qw(tempdir);
use File::Which qw(which);
use JSON::PP qw(encode_json decode_json);
use Test::More;
use YAML::Tiny;

use Amazon::Lambda::Runtime::Builder;
use Amazon::Lambda::Runtime::Builder::Policies;

########################################################################
package Local::Logger;
########################################################################

sub info { return; }
sub warn { die $_[1]; }
sub error { die $_[1]; }

########################################################################
package Local::Builder;
########################################################################

use parent -norequire, qw(Amazon::Lambda::Runtime::Builder);

sub get_dist_dir    { return $_[0]->{dist_dir}; }
sub get_manifest    { return $_[0]->{manifest}; }
sub get_config_file { return $_[0]->{config_file}; }
sub get_logger      { return bless {}, 'Local::Logger'; }
sub _route53        { return $_[0]->{route53}; }
sub _ses            { return $_[0]->{ses}; }

########################################################################
package Local::Route53;
########################################################################

sub ListHostedZonesByName { return { HostedZones => [ map { { Id => $_, Name => "$_." } } keys %{ $_[0]->{mx} } ] }; }

sub ListResourceRecordSets {
  my ( $self, $request ) = @_;

  my $domain  = $request->{HostedZoneId};
  my $servers = $self->{mx}->{$domain};

  return { ResourceRecordSets => [ map { { Name => "$domain.", Type => 'MX', ResourceRecords => [ { Value => $_ } ] } } @{$servers} ] };
}

########################################################################
package Local::SES;
########################################################################

sub DescribeActiveReceiptRuleSet { return { Metadata => { Name => 'inbound' }, Rules => [] }; }

########################################################################
package main;
########################################################################

my $share = -f 'share/lambda-mapping.yml'
  ? abs_path('share')
  : dist_dir('Amazon-Lambda-Runtime-Builder');

my $dir = tempdir( CLEANUP => 1 );

my $builder = bless {
  dist_dir    => $share,
  manifest    => decode_json( read_file("$share/MANIFEST.json") ),
  config_file => "$dir/lambda.env",
}, 'Local::Builder';

my @recipients = qw(help@example.com info@example.com);

########################################################################
sub read_file {
########################################################################
  my ($file) = @_;

  open my $fh, '<', $file
    or die "$file: $OS_ERROR";

  local $RS = undef;

  my $text = <$fh>;

  close $fh;

  return $text;
}

########################################################################
sub write_file {
########################################################################
  my ( $file, $content ) = @_;

  open my $fh, '>', $file
    or die "$file: $OS_ERROR";

  print {$fh} $content;

  close $fh;

  return;
}

########################################################################
# Returns what a sub prints to STDOUT
########################################################################
sub output_of {
########################################################################
  my ($code) = @_;

  my $output = q{};

  open my $fh, '>', \$output
    or die $OS_ERROR;

  my $stdout = select $fh;
  $code->();
  select $stdout;

  return $output;
}

########################################################################
subtest 'configuration' => sub {
########################################################################
  my $config = {
    image   => { handler => 'Example::Handler' },
    lambda  => { name    => 'example' },
    trigger => { type    => 'ses-s3', bucket => 'example-mail', prefix => 'incoming/', recipients => \@recipients },
  };

  YAML::Tiny->new($config)->write("$dir/lambda.yml");
  $builder->_generate_lambda_env;

  my %env = $builder->_read_lambda_env;

  my %expected = (
    TRIGGER_TYPE      => 'ses-s3',
    BUCKET_NAME       => 'example-mail',
    KEY_PREFIX        => 'incoming/',
    S3_EVENT          => 's3:ObjectCreated:*',
    SES_RECIPIENTS    => 'help@example.com,info@example.com',
    RECEIPT_RULE_NAME => 'example',
  );

  foreach my $name ( sort keys %expected ) {
    is( $env{$name}, $expected{$name}, $name );
  }

  ok( !exists $env{RULE_NAME}, 'not mixed up with the EventBridge rule' );
  ok( !exists $env{ROUTE53_PROFILE}, 'no DNS profile unless you set one' );
  is_deeply( $builder->_walk_mapping( \%env )->{missing}, [], 'all required fields present' );
  is_deeply( [ $builder->_validate_constraints( \%env ) ], [], 'no warnings' );
  ok( scalar $builder->_validate_constraints( { %env, SES_RECIPIENTS => q{} } ), 'empty recipients warning' );

  unlink "$dir/lambda.env";
  YAML::Tiny->new( { %{$config}, route53 => { profile => 'dns' } } )->write("$dir/lambda.yml");
  $builder->_generate_lambda_env;
  %env = $builder->_read_lambda_env;
  is( $env{ROUTE53_PROFILE}, 'dns', 'DNS profile' );

  unlink "$dir/lambda.yml";
  $builder->cmd_generate_yaml;
  my $round_trip = YAML::Tiny->read("$dir/lambda.yml")->[0];
  is_deeply( $round_trip->{trigger}->{recipients}, \@recipients, 'round-trip recipients' );

  unlink "$dir/lambda.env";
  $config->{trigger}->{recipients} = $recipients[0];
  YAML::Tiny->new($config)->write("$dir/lambda.yml");
  $builder->_generate_lambda_env;
  %env = $builder->_read_lambda_env;
  is( $env{SES_RECIPIENTS}, $recipients[0], 'one recipient does not have to be a list' );

  unlink "$dir/lambda.env";
  delete $config->{trigger}->{recipients};
  YAML::Tiny->new($config)->write("$dir/lambda.yml");
  eval { $builder->_generate_lambda_env; };
  like( $EVAL_ERROR, qr/trigger.recipients is required/, 'recipients are required' );

  done_testing;
};

########################################################################
subtest 'scaffold' => sub {
########################################################################
  no warnings 'redefine';
  local *Amazon::Lambda::Runtime::Builder::Policies::dist_file = sub { return "$share/$_[1]"; };

  my $policies = Amazon::Lambda::Runtime::Builder::Policies->new( trigger_type => 'ses-s3' );
  ok( $policies->get_policy_enabled->{s3}->{ro}, 'handler can read the message' );

  my $install_dir = "$dir/install";
  make_path($install_dir);

  $builder->_install_templates(
    install_dir  => $install_dir,
    dist_dir     => $share,
    trigger_type => 'ses-s3',
    project_path => 'lib/Example',
    policies     => $policies,
    parameters   => {
      module_name  => 'Example::Handler',
      project_name => 'example',
      bucket_name  => 'example-mail',
      queue_name   => 'example-queue',
      topic_name   => 'example-topic',
    },
  );
  $builder->_install_lambda_config( $install_dir, 'ses-s3', $policies );

  my $config = YAML::Tiny->read("$install_dir/lambda.yml")->[0];
  is( $config->{trigger}->{type},   'ses-s3',       'installed trigger' );
  is( $config->{trigger}->{bucket}, 'example-mail', 'installed bucket' );
  is_deeply( $config->{trigger}->{recipients}, ['help@example.com'], 'sample recipient' );

  my $handler       = read_file("$install_dir/lib/Example/Handler.pm");
  my @registrations = $handler =~ /^(?![#]).*register_event_handler.*$/mg;
  is( scalar @registrations, 1, 'one active event registration' );
  like( $registrations[0], qr/\$EVENT_S3/, 'S3 handler registered' );

  my $event = decode_json( read_file("$share/payload-ses-s3.json") );
  is( $event->{Records}->[0]->{eventSource}, 'aws:s3', 'test payload is an S3 event' );

  done_testing;
};

########################################################################
subtest 'show deployment' => sub {
########################################################################
  local $ENV{BUCKET_NAME} = 'example-mail';
  local $ENV{REGION}      = 'us-west-2';

  my $cache = "$dir/cache";
  make_path($cache);

  write_file( "$cache/lambda-s3-trigger",
    encode_json( [ { events => ['s3:ObjectCreated:*'], filters => [ { name => 'prefix', value => 'incoming/' } ] } ] ) );
  write_file( "$cache/lambda-s3-permission", encode_json( { Policy => '{}' } ) );
  write_file( "$cache/ses-rule-set",         "inbound\n" );
  write_file( "$cache/ses-receipt-rule",     encode_json( { Name => 'example', Recipients => \@recipients } ) );

  my $trigger = $builder->_get_ses_s3_deployment($cache);
  is( $trigger->{type},                     'ses-s3',  'trigger type' );
  is( $trigger->{receipt_rule}->{rule_set}, 'inbound', 'rule set' );

  $builder->{route53} = bless { mx => { 'example.com' => [] } }, 'Local::Route53';

  my $output = output_of( sub { $builder->_render_ses_s3_deployment($trigger) } );
  like( $output, qr/Recipients: \s+ help\@example.com,\sinfo\@example.com/xsm, 'recipients shown' );
  like( $output, qr/Prefix: \s+ incoming/xsm,                                  'S3 details shown' );

  my @domains = $builder->_recipient_domains(qw(a@One.com b@one.com two.com .three.com));
  is_deeply( \@domains, [qw(one.com two.com three.com)], 'addresses, domains and subdomains' );

  done_testing;
};

########################################################################
subtest 'MX record' => sub {
########################################################################
  local %ENV = ( %ENV, TRIGGER_TYPE => 'ses-s3', BUCKET_NAME => 'example-mail', REGION => 'us-west-2' );
  delete @ENV{qw(EXPIRE_DAYS KEY_PREFIX)};

  $builder->{ses}     = bless {}, 'Local::SES';
  $builder->{route53} = bless {
    mx => {
      'ses.com'  => ['10 inbound-smtp.us-west-2.amazonaws.com.'],
      'none.com' => [],
      'else.com' => ['1 smtp.google.com'],
      'east.com' => ['10 inbound-smtp.us-east-1.amazonaws.com'],
    }
    },
    'Local::Route53';

  my %expected = (
    'ses.com'  => [ qr/ses[.]com\ssends\sits\smail\sto\sSES$/xsm,                              qr/ses[.]com\sstill\ssends/xsm ],
    'none.com' => [ qr/--region\sus-west-2\screate-mx-record\snone[.]com$/xsm,                  undef ],
    'else.com' => [ qr/sends\sits\smail\sto\ssmtp[.]google[.]com,\sso\sSES\swill\snot/xsm, undef ],
    'east.com' => [ qr/sends\sits\smail\sto\sinbound-smtp[.]us-east-1/xsm,                     undef ],
    'away.com' => [ qr/no\spublic\sRoute\s53\szone.*add:\saway[.]com\s+MX/xsm,               qr/not\schecked\sfor\saway[.]com/xsm ],
  );

  foreach my $domain ( sort keys %expected ) {
    my ( $build, $teardown ) = @{ $expected{$domain} };

    like( output_of( sub { $builder->_render_mx_records("help\@$domain") } ), $build, "$domain: build" );

    local $ENV{SES_RECIPIENTS} = "help\@$domain";
    my %kept = $builder->_kept_resources;

    is( $kept{'SES rule set:'}, 'inbound', "$domain: rule set" );

    if ($teardown) {
      like( $kept{'MX record:'}, $teardown, "$domain: teardown" );
    }
    else {
      ok( !exists $kept{'MX record:'}, "$domain: nothing to say after a teardown" );
    }
  }

  done_testing;
};

########################################################################
subtest 'make' => sub {
########################################################################
  plan skip_all => 'GNU make required'
    if !which('make');

  my $project = "$dir/make";
  my $bin     = "$project/bin";
  my $cache   = "$project/.cache/example";
  make_path( $bin, $cache );

  write_file( "$project/Makefile", "include $share/Makefile.mk\n" );

  foreach my $name (qw(lambda.env cpanfile policies example.tar.gz)) {
    write_file( "$project/$name", q{} );
  }

  my @make = (
    'make', '-s', '-C', $project, "FRAMEWORK_DIR=$share", 'TRIGGER_TYPE=ses-s3', 'HANDLER_CLASS=Example',
    'FUNCTION_NAME=example', "DIST_TARBALL=$project/example.tar.gz", 'AWS_ACCOUNT=123456789012',
    'BUCKET_NAME=example-mail', 'KEY_PREFIX=incoming/', 'SES_RECIPIENTS=' . join( q{,}, @recipients ),
  );

  # Make only prints recipes; no AWS API calls, Docker builds or deletions.
  foreach my $target (qw(lambda-pipeline lambda-teardown)) {
    open my $fh, '-|', @make, '-n', $target
      or die "make: $OS_ERROR";

    my $output = do { local $RS = undef; <$fh> };
    ok( close $fh, "$target dry run" );

    my @orders
      = $target eq 'lambda-pipeline'
      ? ( [qw(create-bucket set-bucket-ses-policy create-receipt-rule)], [qw(put-bucket-notification create-receipt-rule)] )
      : ( [qw(delete-receipt-rule remove-bucket-notification delete-function)] );

    foreach my $steps (@orders) {
      my $pattern = join '.*', map {quotemeta} @{$steps};
      like( $output, qr/$pattern/sm, join ' -> ', @{$steps} );
    }
  }

  # Projects run these through builder.mk, which must know each one
  my $builder_mk = read_file("$share/builder.mk");
  my $makefile   = read_file("$share/Makefile.mk");

  foreach my $target ( $makefile =~ /[(]MAKE[)]\s(lambda-\w+-(?:pipeline|teardown))$/xsmg ) {
    like( $builder_mk, qr/^\Q$target\E:/xsm, "builder.mk forwards $target" );
  }

  # Run the SES recipes with a helper that only records its arguments
  write_file( "$bin/alr-helper", <<'END_HELPER' );
#!/bin/sh
[ "$1" = report-step ] && exit 0
[ "$1" = --report-step ] && shift 2
echo "$@" >> "$HELPER_LOG"
case "$1" in
  get-active-rule-set) printf '%s' "$RULE_SET" ;;
  delete-receipt-rule) exit ${DELETE_STATUS:-0} ;;
  *) echo '{}' ;;
esac
END_HELPER

  chmod oct '0755', "$bin/alr-helper"
    or die "chmod: $OS_ERROR";

  local $ENV{PATH}       = "$bin:$ENV{PATH}";
  local $ENV{HELPER_LOG} = "$project/helper.log";

  my $run = sub {
    my @args = @_;

    unlink $ENV{HELPER_LOG};
    my $status = system sprintf '%s >/dev/null 2>&1', join q{ }, map {"'$_'"} @make, @args;

    return ( $status, -e $ENV{HELPER_LOG} ? read_file( $ENV{HELPER_LOG} ) : q{} );
  };

  my $rule_set = "$cache/ses-rule-set";

  local $ENV{RULE_SET} = q{};
  my ( $status, $log ) = $run->($rule_set);
  ok( $status, 'stops if there is no active rule set' );
  unlike( $log, qr/create-rule-set/, 'and does not create one' );

  ( $status, $log ) = $run->( 'CREATE_RULE_SET=true', $rule_set );
  is( $status, 0, 'CREATE_RULE_SET=true' );
  like( $log, qr/^create-rule-set\sinbound-mail$/xsm, 'creates one' );
  unlink $rule_set;

  local $ENV{RULE_SET} = 'inbound';
  ( $status, $log ) = $run->( 'CREATE_RULE_SET=true', $rule_set );
  is( $status, 0, 'active rule set found' );
  unlike( $log, qr/create-rule-set/, 'and never replaced' );
  is( read_file($rule_set), "inbound\n", 'name saved' );

  # treat the rest of the pipeline as already done
  my @done = map { ( '-o', "$cache/$_" ) } qw(s3-bucket lambda-s3-trigger);

  foreach my $name (qw(s3-bucket lambda-s3-trigger)) {
    write_file( "$cache/$name", q{} );
  }

  my $rule = "$cache/ses-receipt-rule";

  my @expected = (
    'set-bucket-ses-policy example-mail example incoming/',
    'get-bucket-policy example-mail',
    'create-receipt-rule example example-mail recipients:help@example.com,info@example.com prefix:incoming/',
    'get-receipt-rule example',
  );

  ( $status, $log ) = $run->( @done, $rule );
  is( $status, 0, 'policy and rule' );
  is_deeply( [ split /\n/xsm, $log ], \@expected, 'commands' );

  ( $status, $log ) = $run->( @done, $rule );
  is( $log, q{}, 'nothing to do the second time' );

  my $later = time + 5;
  utime $later, $later, "$project/lambda.env";
  ( $status, $log ) = $run->( @done, $rule );
  is_deeply( [ split /\n/xsm, $log ], \@expected, 'updated when the configuration changes' );

  local $ENV{DELETE_STATUS} = 1;
  ( $status, $log ) = $run->('lambda-ses-teardown');
  ok( $status, 'teardown stops if the rule cannot be deleted' );
  unlike( $log, qr/delete-function/, 'and keeps the Lambda' );

  done_testing;
};

done_testing;

1;
