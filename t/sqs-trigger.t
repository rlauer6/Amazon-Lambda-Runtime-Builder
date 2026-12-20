use strict;
use warnings;

use Cwd qw(abs_path);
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

sub get_dist_dir { return $_[0]->{dist_dir}; }
sub get_manifest { return $_[0]->{manifest}; }
sub get_config_file { return $_[0]->{config_file}; }
sub get_logger { return bless {}, 'Local::Logger'; }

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

########################################################################
sub read_file {
########################################################################
  my ($file) = @_;

  open my $fh, '<', $file or die "$file: $!";
  local $/;
  my $text = <$fh>;
  close $fh;

  return $text;
}

########################################################################
sub write_file {
########################################################################
  my ( $file, $content ) = @_;

  open my $fh, '>', $file or die "$file: $!";
  print {$fh} $content;
  close $fh;

  return;
}

########################################################################
subtest 'SQS configuration' => sub {
########################################################################
  foreach my $type (qw(sqs s3-sqs)) {
    my $config = {
      image   => { handler => 'Example::Handler' },
      lambda  => { name => 'example', timeout => 60 },
      trigger => {
        type  => $type,
        queue => {
          name               => 'example-queue',
          batch_size         => 2,
          visibility_timeout => 180,
          dlq                => { name => 'example-dlq' },
        },
      },
    };

    if ( $type eq 's3-sqs' ) {
      $config->{trigger}->{bucket} = 'example-bucket';
    }

    YAML::Tiny->new($config)->write("$dir/lambda.yml");
    unlink "$dir/lambda.env";

    $builder->_generate_lambda_env;
    my %env = $builder->_read_lambda_env;

    is( $env{TRIGGER_TYPE}, $type, "$type trigger" );
    is( $env{QUEUE_NAME}, 'example-queue', 'queue name' );
    is( $env{DLQ_NAME}, 'example-dlq', 'dead letter queue' );
    is( $env{BATCH_SIZE}, 2, 'batch size' );
    is( $env{VISIBILITY_TIMEOUT}, 180, 'visibility timeout' );
    is( $env{RECEIVE_COUNT}, 3, 'receive count default' );

    is( exists $env{BUCKET_NAME} ? 1 : 0, $type eq 's3-sqs' ? 1 : 0, 'bucket only for S3' );

    my $result = $builder->_walk_mapping( \%env );
    is_deeply( $result->{missing}, [], 'all required fields present' );

    my @warnings = $builder->_validate_constraints( \%env );
    like( join( "\n", @warnings ), qr/VISIBILITY_TIMEOUT/, 'visibility timeout checked' );

    unlink "$dir/lambda.yml";
    $builder->cmd_generate_yaml;

    my $round_trip = YAML::Tiny->read("$dir/lambda.yml")->[0];
    is( $round_trip->{trigger}->{type}, $type, 'round-trip trigger' );
    is( $round_trip->{trigger}->{queue}->{name}, 'example-queue', 'round-trip queue' );
  }

  done_testing;
};

########################################################################
subtest 'SQS policies and scaffold' => sub {
########################################################################
  no warnings 'redefine';
  local *Amazon::Lambda::Runtime::Builder::Policies::dist_file = sub {
    return "$share/$_[1]";
  };

  foreach my $type (qw(sqs s3-sqs)) {
    my $policies = Amazon::Lambda::Runtime::Builder::Policies->new( trigger_type => $type );
    my $enabled  = $policies->get_policy_enabled;

    ok( $enabled->{execution}->{'s3-sqs'}, 'SQS execution policy enabled' );
    ok( $enabled->{execution}->{basic}, 'logging enabled' );
    is( $enabled->{s3}->{ro} ? 1 : 0, $type eq 's3-sqs' ? 1 : 0, 'S3 policy only for S3 trigger' );
    is( $enabled->{sqs}->{ro} ? 1 : 0, $type eq 's3-sqs' ? 1 : 0, 'no additional SQS policy for direct trigger' );

    my $install_dir = "$dir/$type";
    make_path($install_dir);

    $builder->_install_templates(
      install_dir  => $install_dir,
      dist_dir     => $share,
      trigger_type => $type,
      project_path => 'lib/Example',
      policies     => $policies,
      parameters   => {
        module_name  => 'Example::Handler',
        project_name => 'example',
        bucket_name  => 'example-bucket',
        queue_name   => 'example-queue',
        topic_name   => 'example-topic',
      },
    );
    $builder->_install_lambda_config( $install_dir, $type, $policies );

    my $config = YAML::Tiny->read("$install_dir/lambda.yml")->[0];
    is( $config->{trigger}->{type}, $type, 'installed trigger' );
    is( $config->{trigger}->{queue}->{name}, 'example-queue', 'installed queue name' );

    my $handler = read_file("$install_dir/lib/Example/Handler.pm");
    my @registrations = $handler =~ /^(?!#).*register_event_handler.*$/mg;
    is( scalar @registrations, 1, 'one active event registration' );
    like( $registrations[0], qr/\$EVENT_SQS/, 'SQS handler registered' );
  }

  my $event = decode_json( read_file("$share/payload-sqs.json") );
  is( $event->{Records}->[0]->{eventSource}, 'aws:sqs', 'direct test payload' );
  ok( exists decode_json( $event->{Records}->[0]->{body} )->{message}, 'decoded application message' );

  done_testing;
};

########################################################################
subtest 'deployment without S3 sentinels' => sub {
########################################################################
  local $ENV{QUEUE_NAME} = 'example';
  local $ENV{DLQ_NAME};
  delete $ENV{DLQ_NAME};

  my $cache = "$dir/cache";
  make_path($cache);

  foreach my $name (qw(sqs-queue sqs-dlq)) {
    write_file( "$cache/$name", encode_json( {
      Attributes => {
        QueueArn               => "arn:aws:sqs:us-east-1:123456789012:$name",
        VisibilityTimeout      => 360,
        MessageRetentionPeriod => 86400,
      },
    } ) );
  }

  write_file( "$cache/sqs-queue-redrive", encode_json( {
    Attributes => { RedrivePolicy => encode_json( { maxReceiveCount => '3' } ) },
  } ) );
  write_file( "$cache/lambda-sqs-trigger", encode_json( { State => 'Enabled', BatchSize => 1 } ) );

  my $trigger = $builder->_get_sqs_deployment($cache);
  is( $trigger->{type}, 'sqs', 'direct trigger type' );
  is( $trigger->{queue}->{name}, 'example', 'queue name' );
  is( $trigger->{dlq}->{name}, 'example-dlq', 'default DLQ name' );
  is( $trigger->{redrive}->{max_receive_count}, 3, 'redrive count' );
  is( $trigger->{event_source_mapping}->{state}, 'Enabled', 'mapping state' );
  ok( !exists $trigger->{bucket}, 'no bucket' );
  ok( !exists $trigger->{permission}, 'no invoke permission' );

  local $ENV{BUCKET_NAME} = 'example-bucket';
  write_file( "$cache/lambda-s3-sqs-trigger", encode_json( [ { id => 'test' } ] ) );
  write_file( "$cache/sqs-queue-policy", encode_json( { Attributes => { Policy => '{}' } } ) );
  write_file( "$cache/lambda-sqs-permission", encode_json( { Policy => '{}' } ) );

  $trigger = $builder->_get_s3_sqs_deployment($cache);
  is( $trigger->{type}, 's3-sqs', 'legacy trigger type' );
  is( $trigger->{bucket}->{name}, 'example-bucket', 'legacy bucket name' );
  is( $trigger->{notification}->{id}, 'test', 'legacy notification' );
  is_deeply( $trigger->{queue}->{policy}, {}, 'legacy queue policy' );
  is_deeply( $trigger->{permission}, {}, 'legacy invoke permission' );

  done_testing;
};

########################################################################
subtest 'make pipelines' => sub {
########################################################################
  plan skip_all => 'GNU make required'
    if !which('make');

  my $project = "$dir/make";
  make_path($project);

  write_file( "$project/Makefile", "include $share/Makefile.mk\n" );
  foreach my $name (qw(lambda.env cpanfile policies example.tar.gz)) {
    write_file( "$project/$name", q{} );
  }

  # Make only prints recipes; no AWS API calls, Docker builds or deletions.
  foreach my $type (qw(sqs s3-sqs)) {
    foreach my $target (qw(lambda-pipeline lambda-teardown)) {
      open my $fh, '-|', 'make', '-n', '-C', $project,
        "FRAMEWORK_DIR=$share", "TRIGGER_TYPE=$type", 'HANDLER_CLASS=Example',
        'FUNCTION_NAME=example', "DIST_TARBALL=$project/example.tar.gz",
        'AWS_ACCOUNT=123456789012', 'BUCKET_NAME=example-bucket', $target
        or die "make: $!";

      my $output = join q{}, <$fh>;
      ok( close $fh, "$type $target dry run" );

      if ( $target eq 'lambda-pipeline' ) {
        like( $output, qr/create-eventsource-mappings/, 'event mapping created' );
        like( $output, qr/create-queue/, 'queue created' );
        like( $output, qr/set-queue-redrive-policy/, 'redrive policy set' );
        if ( $type eq 's3-sqs' ) {
          like( $output, qr/put-bucket-notification/, 'S3 notification configured' );
          like( $output, qr/set-queue-bucket-policy/, 'S3 queue policy configured' );
        }
        else {
          unlike( $output, qr/put-bucket-notification|set-queue-bucket-policy|add-permission/, 'no S3 configuration or invoke permission' );
        }
      }
      else {
        like( $output, qr/delete-queue/, 'queues removed' );
        like( $output, qr/delete-eventsource-mappings/, 'event mapping removed' );
        if ( $type eq 's3-sqs' ) {
          like( $output, qr/remove-bucket-notification/, 'S3 notification removed' );
        }
        else {
          unlike( $output, qr/remove-bucket-notification/, 'no S3 teardown' );
        }
      }
    }
  }

  # The DLQ name contains the main queue name. It must not match it.
  my $bin = "$project/bin";
  make_path($bin);

  write_file( "$bin/alr-helper", <<'END_HELPER' );
#!/bin/sh
if [ "$1" = report-step ]; then
    exit 0
fi
if [ "$1" = --report-step ]; then
    shift 2
fi
case "$1" in
    list-queues)
        echo '{"QueueUrls":["https://sqs.us-east-1.amazonaws.com/123456789012/example-dlq"]}'
        ;;
    create-queue)
        echo "$2" >> "$QUEUE_LOG"
        ;;
    get-queue-attributes)
        echo '{"Attributes":{}}'
        ;;
    *)
        exit 1
        ;;
esac
END_HELPER

  chmod oct '0755', "$bin/alr-helper" or die "chmod: $!";

  local $ENV{PATH} = "$bin:$ENV{PATH}";
  local $ENV{QUEUE_LOG} = "$project/created-queues";

  my $status = system 'make', '-s', '-C', $project,
    "FRAMEWORK_DIR=$share", 'TRIGGER_TYPE=sqs', 'HANDLER_CLASS=Example',
    'FUNCTION_NAME=example', "DIST_TARBALL=$project/example.tar.gz",
    'AWS_ACCOUNT=123456789012', 'QUEUE_NAME=example',
    "$project/.cache/example/sqs-queue";

  is( $status, 0, 'queue creation with existing DLQ' );
  is( read_file($ENV{QUEUE_LOG}), "example\n", 'only the missing main queue is created' );

  done_testing;
};

done_testing;

1;
