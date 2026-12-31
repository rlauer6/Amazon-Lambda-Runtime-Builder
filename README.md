# Table of Contents

* [NAME](#name)
* [SYNOPSIS](#synopsis)
* [DESCRIPTION](#description)
  * [Installation](#installation)
  * [Commands](#commands)
  * [Other tools](#other-tools)
* [COMMANDS](#commands)
  * [install](#install)
    * [Extra permissions](#extra-permissions)
  * [build-lambda](#build-lambda)
  * [teardown-lambda](#teardown-lambda)
  * [run](#run)
  * [clear-cache](#clear-cache)
  * [check](#check)
  * [check-env-file](#check-env-file)
  * [generate-yaml](#generate-yaml)
  * [show-deployment](#show-deployment)
* [OPTIONS](#options)
* [CONFIGURATION](#configuration)
  * [Trigger types](#trigger-types)
  * [Deleting old files](#deleting-old-files)
  * [Resources that remain](#resources-that-remain)
  * [Receiving mail](#receiving-mail)
  * [VPC configuration](#vpc-configuration)
  * [lambda.yml structure](#lambdayml-structure)
  * [config.mk](#configmk)
  * [lambda-mapping.yml](#lambda-mappingyml)
* [WORKFLOW](#workflow)
  * [Phase 1 - Build the container image](#phase-1---build-the-container-image)
  * [Phase 2 - Provision function and event source](#phase-2---provision-function-and-event-source)
  * [Phase 3 - Teardown](#phase-3---teardown)
  * [The policies files](#the-policies-files)
* [MAKEFILE VARIABLES](#makefile-variables)
  * [Identity and image](#identity-and-image)
  * [Build](#build)
  * [Function configuration and logging](#function-configuration-and-logging)
  * [Policies](#policies)
  * [Triggers](#triggers)
  * [Function URL / streaming](#function-url--streaming)
* [MAKEFILE TARGETS](#makefile-targets)
  * [If you prefer make](#if-you-prefer-make)
  * [Primary Targets](#primary-targets)
  * [Per-trigger Pipelines](#per-trigger-pipelines)
  * [Event Trigger and Function URL Targets](#event-trigger-and-function-url-targets)
  * [Image Layer Targets](#image-layer-targets)
  * [Internal Targets](#internal-targets)
* [REQUIRED IAM PERMISSIONS](#required-iam-permissions)
    * [ECR](#ecr)
    * [IAM](#iam)
    * [Lambda](#lambda)
    * [SQS / SNS / S3 / EventBridge / STS](#sqs--sns--s3--eventbridge--sts)
    * [Additional permissions (not verified by check)](#additional-permissions-not-verified-by-check)
    * [Handler Runtime Permissions](#handler-runtime-permissions)
* [SEE ALSO](#see-also)
* [AUTHOR](#author)
* [LICENSE](#license)
# NAME

Amazon::Lambda::Runtime::Builder - scaffolding, environment checker, and
deployment toolchain for Perl Lambda container images

# SYNOPSIS

    # Create a project that handles files as they arrive in S3
    alr-builder install MyApp s3-direct

    # Create it in a specific directory
    alr-builder install --install-dir /path/to/my-lambda MyApp s3-direct

    # Verify tools and IAM permissions before your first build
    alr-builder check

    # Build and deploy the Lambda - full pipeline, with progress and logging
    alr-builder build

    # Run one step of the pipeline, or list them
    alr-builder run update-function
    alr-builder run

    # Show what is deployed
    alr-builder show-deployment

    # Tear it all down when finished
    alr-builder teardown

    # Validate lambda.env (or lambda.yml) against this Lambda's requirements
    alr-builder check-env-file

    # Migrate an existing lambda.env to lambda.yml
    alr-builder generate-yaml

    # Work with one AWS resource, such as a DNS record, a queue or a bucket
    alr-helper help

# DESCRIPTION

`Amazon::Lambda::Runtime::Builder` is the companion deployment tool for
[Amazon::Lambda::Runtime](https://metacpan.org/pod/Amazon%3A%3ALambda%3A%3ARuntime). It provides the tooling around the Perl
runtime itself: scaffolding a project, generating and validating
configuration, verifying the build environment, building and pushing
container images, provisioning the Lambda function and trigger
infrastructure, and tearing the deployment down again.

Seven trigger types are supported - `sqs`, `s3-sqs`, `s3-direct`,
`ses-s3`, `eventbridge`, `sns`, and `alb` - selected with a single
`TRIGGER_TYPE` value and provisioned by a single command,
`alr-builder build`. See ["CONFIGURATION"](#configuration) and ["WORKFLOW"](#workflow).

## Installation

You need Perl 5.16 or later, a C compiler, `make`, Docker, and the
development libraries for OpenSSL, expat and libzip. On Debian or Ubuntu:

    sudo apt-get install -y build-essential cpanminus curl libssl-dev libexpat1-dev libzip-dev

    sudo cpanm --mirror-only \
      --mirror https://cpan.openbedrock.net/orepan2 \
      --mirror https://cpan.metacpan.org \
      Amazon::Lambda::Runtime::Builder

You need both mirrors. The first one has
`Amazon::Lambda::Runtime::Builder` itself and the `Amazon::API::*` classes
that call AWS. The classes are generated from the AWS definitions and are not
on CPAN
([see why](https://metacpan.org/pod/Amazon::API#Why-aren%27t-all-AWS-services-included-in-the-distribution-or-available-on-CPAN%3F)).
Everything else comes from CPAN. You can
[verify the signatures](https://cpan.openbedrock.net/signature/index.html)
of the classes before you install them.

This is only for `Amazon::Lambda::Runtime::Builder` itself. The images that
you build use public CPAN. If your handler uses one of the `Amazon::API::*`
classes, set `RESOLVER` in `config.mk`:

    RESOLVER = 02packages,https://cpan.openbedrock.net/orepan2

## Commands

You can abbreviate a command to a unique prefix, such as `build` for
`build-lambda`. See ["COMMANDS"](#commands) for details.

- **install** - copies the project scaffold (handler template,
managed-policy list, and the `make` integration files) into a target
directory.
- **build-lambda** - builds and deploys the Lambda by running the
full pipeline, with live progress and a timestamped build log. Abbreviate
as `build`.
- **teardown-lambda** - tears the deployment down (same progress and
logging). It removes as much as it can, lists any steps that failed, and
shows the resources that remain because they hold data or may be shared, such
as a bucket. See ["Resources that remain"](#resources-that-remain).
Exits with an error if anything failed. Abbreviate as `teardown`.
- **run** - runs one step, such as `update-function` or `invoke`, with
the same progress and logging as a build. Lists the steps if you don't name
one.
- **clear-cache** - forgets what was built, so that the next build
checks everything again. Nothing in AWS is changed.
- **check** - verifies that required system tools are present on
your `PATH` and confirms that your AWS credentials have sufficient
permissions to build and deploy.
- **check-env-file** - validates `lambda.env` (or `lambda.yml`, if
present) against this Lambda's configuration requirements, reporting
missing required values, customized values, and values using defaults.
- **generate-yaml** - migrates an existing, hand-written `lambda.env`
to a minimal `lambda.yml`, the starting point for the generate-on-demand
workflow described in ["CONFIGURATION"](#configuration).
- **show-deployment** - shows what is deployed, and what would remain
after a teardown.

## Other tools

A second CLI - `alr-helper` - wraps the AWS API calls the
Makefiles invoke (ECR, IAM, Lambda, SQS, SNS, S3, EventBridge, ELBv2,
CloudWatch Logs, STS, SES, Route 53). The makefiles use it, and you can use
it to look at one resource, or for something that a build leaves up to you,
such as DNS records. See `perldoc Amazon::Lambda::Runtime::Builder::Helper`.

Use `alr-builder build` and `alr-builder teardown` for the full
build/deploy and teardown lifecycle; they run the `make` pipeline and add
live per-step progress and a timestamped build log. To run or re-run an
individual step - build just the image, invoke the function, push a
code-only update - use `alr-builder run` with one of the ["MAKEFILE
TARGETS"](#makefile-targets).

# COMMANDS

## install

    alr-builder [--install-dir DIR] [--force] install \
      project-name [trigger-type] [permission ...]

Creates a new Lambda project scaffold.

`project-name` may be given as a short application name such as
`MyApp`.  The builder normalizes that name into the Lambda handler
distribution and module names.  For example:

    MyApp
      -> MyApp-Lambda-Handler
      -> MyApp::Lambda::Handler

Unless `--install-dir` is supplied, the project is created in a
directory named for the normalized project.

`install` shows every file of the scaffold. Files that were already there are
marked as `kept`, `replaced` or `updated`.

The optional `trigger-type` selects the event source for the Lambda.
Supported trigger types are:

    alb
    eventbridge
    sns
    s3-direct
    ses-s3
    sqs
    s3-sqs

If no trigger type is supplied, `eventbridge` is used.

`install` creates an initial `lambda.yml` tailored to the selected
trigger type. The generated file contains the trigger-specific settings
needed for a working deployment and is intended to be usable as-is after
reviewing the application-specific values.

`region` is optional and is not included in the generated trigger
templates. If omitted, `us-east-1` is used, even if `AWS_REGION` is set,
so that a project is always deployed to the same place. To deploy elsewhere, add
the desired region to `lambda.yml`:

    region: us-west-2

For example, executing:

    alr-builder install MyApp s3-direct

...will create an S3-triggered project with the default permissions associated
with `s3-direct`. It creates only the files for that trigger:

    lib/MyApp/Lambda/Handler.pm            - sends events to the class below
    lib/MyApp/Lambda/Handler/Event/S3.pm   - your code goes in on_s3_event
    lambda.yml                             - configuration
    policies                               - AWS managed policies for the role
    Makefile.builder, project.mk

With `--streaming` the handler also has an example of a streaming response
for a Function URL. See ["Function URL / streaming"](#function-url--streaming).

`install` never replaces a file that you may have changed, unless you use
`--force`. To handle another type of event in the same project, run it again
with that trigger type. It adds the event class and shows you the line to add
to your handler.

### Extra permissions

A Lambda often needs access to AWS services unrelated to the service
that triggers it. Additional AWS managed policies can be enabled when
the project is installed by adding one or more permission specifications
after the trigger type:

    service:ro
    service:full

These permission specifications select from the AWS managed policies that
the builder knows. For example:

    alr-builder install MyApp s3-direct dynamodb:full

Multiple managed service permissions may be supplied:

    alr-builder install MyApp s3-direct dynamodb:full ssm:ro

The available service categories and access levels come from the
`policies.json` shipped with the builder. Not every service has both
`ro` and `full` variants.

For permissions that cannot be expressed using the supplied AWS managed
policies, custom inline IAM policies may also be provided. See
["Inline custom policies"](#inline-custom-policies).

## build-lambda

    alr-builder build-lambda [VAR=value ...]
    alr-builder build                          # abbreviation

Builds and provisions the Lambda for the configured `TRIGGER_TYPE` by
running the framework's pipeline (the `lambda-pipeline` target). Run it from a configured project directory.  Before
invoking the build pipeline, `alr-builder` ensures `lambda.env`
reflects the current `lambda.yml`, when that workflow is in use.
The build requires a configured function name and will abort if
`FUNCTION_NAME` is unset.

While the pipeline runs you get:

- live, per-step progress rendered as the pipeline runs;
- a timestamped build log at
`.cache/<function-name>/build-<timestamp>.log`, symlinked
in the current directory as `build.log` (older logs are pruned
automatically);
- an elapsed-time summary on completion, and on failure the tail of
the log plus its path.

Any trailing `VAR=value` arguments are passed through to `make`. Returns
`make`'s exit status. Abbreviate as `alr-builder build`.

## teardown-lambda

    alr-builder teardown-lambda [VAR=value ...]
    alr-builder teardown                       # abbreviation

Tears the deployment down by running the `lambda-teardown` target, with
the same live progress reporting and build log used by `build-lambda`.
See ["Phase 3 - Teardown"](#phase-3---teardown) for exactly what is and isn't removed. The
platform ECR repository is left in place by design. Abbreviate as
`alr-builder teardown`.

## run

    alr-builder run [target [VAR=value ...]]

Runs one of the ["MAKEFILE TARGETS"](#makefile-targets) with the same live progress, build log
and options as `build-lambda`. Without a target, lists them.

    alr-builder run update-function
    alr-builder run lambda-function-url
    alr-builder run invoke PAYLOAD=my-event.json

Shows what `invoke`, `test-streaming` and `lambda-function-url` have to
show. Anything else that a target prints is in the build log.

## clear-cache

    alr-builder clear-cache

Forgets what was built and created for this function. The next build checks
everything in AWS again and creates only what is missing. Use it if you
deleted something yourself, or changed the name of a queue, topic or bucket
after you deployed. Nothing in AWS is changed, and the build logs are kept.

## check

    alr-builder check

Verifies that your environment is ready to build and deploy. Checks two
things:

**Required system tools** - `docker` and `make` must be on your
`PATH`. `curl` is checked as an optional tool. The tool list comes from
`MANIFEST.json`. Missing required tools are reported as errors.

**IAM permissions** - calls `SimulatePrincipalPolicy` using your
current credentials to confirm your IAM identity has the baseline
permissions required to build and deploy. See ["REQUIRED IAM
PERMISSIONS"](#required-iam-permissions) for the full list, including additional permissions
required by some features and teardown operations.

If the IAM modules are not installed, tool checks still run but permission
checking is skipped with a warning.

## check-env-file

    alr-builder check-env-file

Validates the project's configuration against this Lambda's requirements
(see ["CONFIGURATION"](#configuration)). Reads `lambda.env` if present - an absent
`lambda.env` is treated as "nothing configured yet", useful for seeing
the full set of required and defaulted values for a brand-new project -
and reports three groups:

- **MISSING (required)** - required values with no default that are
not set. `image.handler` (`HANDLER_CLASS`) and `trigger.type`
(`TRIGGER_TYPE`) are required for every trigger type. Each trigger type
adds its own required values: `trigger.bucket` (`BUCKET_NAME`) for
`s3-sqs`, `s3-direct` and `ses-s3`, `trigger.recipients`
(`SES_RECIPIENTS`) for `ses-s3`, `trigger.topic_name` (`TOPIC_NAME`)
for `sns`, and `trigger.listener_arn` (`LISTENER_ARN`) for `alb`.
- **Customized** - values present in `lambda.env` that differ from
their `lambda-mapping.yml` default, or have no default at all.
- **Using defaults** - values not set in `lambda.env`, and the
default that applies in their place.

Fields are scoped to the active `trigger.type` via `lambda-mapping.yml`'s
`applies_to`, so only the values relevant to your trigger are reported.
Exits non-zero if required values are missing or VPC configuration is invalid.

## generate-yaml

    alr-builder generate-yaml

Migrates an existing `lambda.env` to `lambda.yml`. Requires
`lambda.env` to exist and `lambda.yml` to not already exist - this is a
one-time migration step, not something to re-run once `lambda.yml` is
your source of truth (see ["CONFIGURATION"](#configuration)).

Performs the same validation as `check-env-file` first; if any required
values are missing, no `lambda.yml` is written and the missing fields
are reported instead. Otherwise, writes a minimal `lambda.yml`
containing only values that differ from their defaults (plus any field
with no default) - fields matching their default are omitted, since
`Makefile.mk` applies the same defaults via `lambda-mapping.yml`.

## show-deployment

    alr-builder [--json] show-deployment

Shows the deployed function, its trigger and its log group, and the
resources that would remain after a teardown (see ["Resources that
remain"](#resources-that-remain)). Run it from the project directory after a build, because most of
what it shows was saved by the build.

The state of an EventBridge rule comes from AWS, because you can disable the
rule without a build. With `--json` it prints only the deployment.

# OPTIONS

- `--color|--no-color`

    Turns color status messages printed during a build or teardown on or off.

- `--install-dir|-i` DIR

    Directory to create the project in. Default: a directory named for the
    project in the current directory. Used by `install`.

- `--bucket-name|-b` NAME
- `--queue-name|-q` NAME
- `--topic-name|-t` NAME

    The bucket, queue or topic in the `lambda.yml` that `install` creates.

- `--create-bucket`

    Create the bucket if it doesn't exist. Used by `build-lambda`, for triggers
    that have a bucket. Otherwise the build stops if there is no bucket.

- `--json`

    Print JSON. Used by `show-deployment`.

- `--config-file|-c` FILE

    Configuration file to read. Defaults to `lambda.env` (falling back to the
    `LAMBDA_ENV`/`LAMBDA_YAML` environment variables).

- `--route53-profile` NAME

    AWS named profile for the account that manages your DNS, if it isn't the
    account that the Lambda is in. `--dns-profile` is an alias. Overrides
    `route53.profile` in `lambda.yml`. Used only to check where a domain's mail
    goes for the `ses-s3` trigger. See ["Receiving mail"](#receiving-mail).

- `--profile|-p` NAME

    AWS named profile to use for this command. Sets `AWS_PROFILE`, unless
    `lambda.env` sets it.

- `--force|-f`

    Do not ask before `install` creates a project, and replace files that are
    already there, including your handler, `lambda.yml` and `policies`.

- `--streaming`

    Include an example of a streaming response in the handler that `install`
    creates.

- `--alb-path` PATH

    Path for the `alb` trigger in the `lambda.yml` that `install` creates.
    Default: `/health`.

- `--log-level|-l` LEVEL

    Log verbosity. Accepts Log4perl level names: `trace`, `debug`, `info`
    (default), `warn`, `error`, `fatal`.

- `--help|-h`

    Display usage information.

# CONFIGURATION

The build pipeline ultimately consumes `lambda.env`, a flat
`KEY = value` file read by `Makefile.mk`.  Project configuration can
either be maintained directly in that file or expressed in
`lambda.yml`, from which `alr-builder` generates `lambda.env`.

- **Hand-written** - edit `lambda.env` directly. This is the
original, and still fully supported, workflow. Run `alr-builder
check-env-file` to verify it against `lambda-mapping.yml`'s requirements.
- **Generated from lambda.yml** - write a `lambda.yml` describing
only the values that matter for your Lambda; everything else comes from
`lambda-mapping.yml`'s defaults. `alr-builder` regenerates `lambda.env`
from `lambda.yml` automatically whenever `lambda.yml` is newer than
`lambda.env`, or when `lambda-mapping.yml`'s mapping version has changed
since `lambda.env` was last generated. A generated `lambda.env` begins
with a header noting it is generated; hand edits to it are overwritten
the next time `lambda.yml` changes.

To move an existing `lambda.env` to the `lambda.yml` workflow, run
`alr-builder generate-yaml` once.

## Trigger types

`trigger.type` (`TRIGGER_TYPE`) selects the event source and the
pipeline that provisions it:

- **sqs** - application messages delivered directly to an SQS queue, with
a dead-letter queue and configurable reserved concurrency. No S3 bucket
or S3 queue policy is required.
- **s3-sqs** - S3 object events delivered through an SQS queue (with
a dead-letter queue and configurable reserved concurrency). The recommended
pattern for serialized, at-least-once processing.
- **s3-direct** - S3 bucket notifications invoking the Lambda directly.
- **ses-s3** - mail received by SES. A receipt rule saves each message
to the bucket and the bucket invokes the Lambda, so your handler receives
an ordinary S3 event. See ["Receiving mail"](#receiving-mail).
- **eventbridge** - an EventBridge scheduled rule.
- **sns** - an SNS topic subscription.
- **alb** - an Application Load Balancer listener rule forwarding a
path to the Lambda. `path` is a **regular expression** matched against the
request path. Requires an existing ALB; use an HTTPS listener for TLS. The
rule is created on first deploy and modified in place when `path` or
`priority` change.

A Function URL with streaming responses is also available for any function
(see `lambda-function-url` and `test-streaming` in ["MAKEFILE TARGETS"](#makefile-targets));
it is independent of `TRIGGER_TYPE`.

## Deleting old files

A trigger with a bucket can delete files after a number of days:

    trigger:
      type: s3-direct
      bucket: my-input-bucket
      prefix: incoming/
      expire_days: 30

The build adds an S3 lifecycle rule, named for the function, that covers
only files under `prefix`. **Without a prefix it covers every file in the
bucket.** The build and `show-deployment` tell you which. The bucket's other
rules are never changed. AWS applies lifecycle rules about once a day, and a
new rule also applies to files that are already there.

Change `expire_days` and build again to update the rule, or remove it to
delete the rule. If you have never set it, the builder does not look at the
bucket's lifecycle rules.

For anything else, such as storage classes or old versions, see
`put-lifecycle-rule` in `perldoc Amazon::Lambda::Runtime::Builder::Helper`.

Teardown keeps the rule with the bucket, so that files left behind are
still deleted. To remove it:

    alr-helper delete-lifecycle-rule my-input-bucket function-name

## Resources that remain

A teardown never deletes a bucket, an SES rule set, an SNS topic or a DNS
record. When it finishes, it lists the ones that remain. For example, for the
`ses-s3` trigger:

    Resources Remaining

      Bucket   my-mail-bucket
               12 messages under incoming/ (1.4 MB), newest 2026-12-27
               Deleted 30 days after they arrive

      SES      Rule set inbound
               It has no rules.

      DNS      example.com

               Receiving mail
                 MX     (domain)  inbound-smtp.us-east-1.amazonaws.com
                 Not needed if you no longer want to receive mail on this domain.
                 To delete it:
                   alr-helper delete-dns-record example.com MX

               Sending mail
                 TXT    _dmarc          DMARC
                 CNAME  abc._domainkey  DKIM
                 Keep these if you send mail from this domain.

The number of files and how long they are kept come from the bucket, not from
`lambda.yml`. Counting stops at 10,000 files. The command to delete the MX
record is shown only if no other SES rule accepts mail for the domain. If
something can't be read, the list says so and the teardown still succeeds.

`show-deployment` shows the same list before you tear anything down.

## Receiving mail

The `ses-s3` trigger runs your Lambda for each message that SES receives:

    trigger:
      type: ses-s3
      bucket: my-mail-bucket
      prefix: incoming/
      recipients:
        - help@example.com

A recipient may be an address, a domain, or a domain that starts with a
dot, which matches its subdomains. There must be at least one, because an
SES rule without recipients accepts mail for every verified domain.

Before you build, verify the domain in SES, in a region where SES can
receive mail.

SES uses one receipt rule set at a time in each region. The builder adds
its rule to the active rule set, after any rules that are already there,
and changes nothing else in it. If no rule set is active the build stops.
To create one and make it active:

    CREATE_RULE_SET=true alr-builder build

The builder never changes your DNS, but if Route 53 manages the domain a
build tells you whether its mail goes to SES. If the domain does not receive
mail yet, this sends its mail to SES:

    alr-helper create-mx-record example.com

**An MX record redirects all mail for the domain**, so that command stops if
the domain already receives mail somewhere else. Use a subdomain instead.

If another AWS account manages your DNS, name a profile for that account in
`lambda.yml`, or use `--route53-profile`. Only DNS commands use it; the
Lambda is still built with your usual profile:

    route53:
      profile: dns-account

If your DNS is managed elsewhere, the build shows the record to add there.

Mail that you send on is less likely to be treated as spam if the domain
also has DKIM, which you turn on in SES, and a DMARC record:

    alr-helper create-dns-record _dmarc.example.com TXT 'v=DMARC1; p=none'

SES writes a message named `AMAZON_SES_SETUP_NOTIFICATION` to the bucket
when the rule is created. It invokes your Lambda, which proves that
everything after SES works, but it isn't mail, so your handler should skip
it.

Teardown deletes the receipt rule before anything else, so that mail is
rejected rather than saved with nothing to process it. The rule set, the
bucket and its policy are kept. If you change `rule_name`, delete the old
rule yourself with `alr-helper delete-receipt-rule`.

## VPC configuration

Any trigger type may attach its Lambda to an existing VPC:

    lambda:
      vpc:
        subnet_ids:
          - subnet-0123456789abcdef0
          - subnet-1234567890abcdef0
        security_group_ids:
          - sg-0123456789abcdef0

Both lists must be non-empty (at most 16 subnets and 5 security groups).
The IDs must refer to resources in the same VPC and region. The builder
validates list structure and ID syntax, not the network topology.

`lambda.env` represents the lists as comma-separated values in
`VPC_SUBNET_IDS` and `VPC_SECURITY_GROUP_IDS`. `generate-yaml` restores
them as YAML lists. No VPC settings are emitted if omitted.

The deployment pipeline attaches `AWSLambdaVPCAccessExecutionRole` to
the execution role before creating or updating the VPC configuration.
The project's `policies` file is not modified. The additional policy
is retained on subsequent builds; the builder does not detach managed
policies automatically. The deploying principal must also be permitted
to describe the referenced EC2 network resources.

For an existing function, edit the YAML and run `alr-builder build-lambda`
or `alr-builder run update-lambda-configuration`. VPC changes can take several minutes;
the VPC pipeline waits up to 300 seconds by default (`VPC_WAIT` overrides
this). Omitting the VPC block does not detach an existing function.
To detach explicitly, remove the VPC settings from the YAML, regenerate
`lambda.env`, and use `alr-helper update-function-configuration`
with a JSON file containing `VpcConfig` with empty `SubnetIds` and
`SecurityGroupIds` arrays, then refresh the deployment configuration.

The selected subnets and security groups must allow access to the
application's private resources. External service access requires
appropriate routing or VPC endpoints. This builder does not create or
modify VPCs, subnets, security groups or routes.

## lambda.yml structure

Fields common to every trigger type:

    image:
      repo: ...            # ECR repository / image name (REPO_NAME)
      handler: ...         # Perl handler class (HANDLER_CLASS) - required
    lambda:
      name: ...            # function name (FUNCTION_NAME)
      timeout: ...         # seconds (TIMEOUT)
      memory: ...          # MB (MEMORY)
      concurrency: ...     # reserved concurrency (CONCURRENCY)
    role:
      name: ...            # IAM role name (ROLE_NAME)
    log_retention: ...     # CloudWatch retention in days (LOG_RETENTION)
    platform_image: ...    # optional platform layer image (PLATFORM_IMAGE)
    route53:
      profile: ...         # profile for the account that manages DNS (ROUTE53_PROFILE)
    overlay: ...           # optional overlay image name (OVERLAY)
    trigger:
      type: ...            # one of sqs, s3-sqs, s3-direct, ses-s3, eventbridge, sns, alb - required

Trigger-specific `trigger:` keys, by `type`:

    # sqs (uses the same queue fields as s3-sqs)
    trigger:
      type: sqs
      queue:
        name: my-work-queue

    # s3-sqs
    trigger:
      type: s3-sqs
      bucket: ...          # source S3 bucket (BUCKET_NAME) - required
      prefix: ...          # key prefix filter (KEY_PREFIX)
      expire_days: ...     # delete files after this many days (EXPIRE_DAYS)
      event: ...           # S3 event type (S3_EVENT)
      queue:
        name: ...                     # (QUEUE_NAME)
        batch_size: ...               # (BATCH_SIZE)
        visibility_timeout: ...       # seconds (VISIBILITY_TIMEOUT)
        retention: ...                # seconds (RETENTION)
        receive_count: ...            # max receives before DLQ (RECEIVE_COUNT)
        partial_batch_response: ...   # true/false (PARTIAL_BATCH_RESPONSE)
        dlq:
          name: ...          # DLQ name (DLQ_NAME)
          retention: ...     # seconds (DLQ_RETENTION)

    # s3-direct
    trigger:
      type: s3-direct
      bucket: ...          # source S3 bucket (BUCKET_NAME) - required
      prefix: ...          # key prefix filter (KEY_PREFIX)
      expire_days: ...     # delete files after this many days (EXPIRE_DAYS)
      event: ...           # S3 event type (S3_EVENT)

    # ses-s3
    trigger:
      type: ses-s3
      bucket: ...          # bucket that SES saves mail to (BUCKET_NAME) - required
      prefix: ...          # key prefix (KEY_PREFIX)
      expire_days: ...     # delete mail after this many days (EXPIRE_DAYS)
      recipients: [...]    # addresses or domains (SES_RECIPIENTS) - required
      rule_name: ...       # receipt rule name (RECEIPT_RULE_NAME; default lambda.name)

    # eventbridge
    trigger:
      type: eventbridge
      schedule: ...        # schedule expression (SCHEDULE_EXPRESSION)
      rule_name: ...       # rule name (RULE_NAME)

    # sns
    trigger:
      type: sns
      topic_name: ...      # SNS topic name (TOPIC_NAME) - required

    trigger:
      type: alb
      listener_arn: ...    # existing listener ARN (LISTENER_ARN) - required
      path: ...            # path regex to route (ALB_PATH; default /build)
      host: ...            # only for this host name (ALB_HOST)
      priority: ...        # listener-rule priority (RULE_PRIORITY; default 999)

`priority` defaults to `999` so that, on a shared ALB, this path-only rule
is evaluated after any host-specific or more-specific rules already present.
On a shared load balancer, prefer adding a host condition to scope the rule
to your own hostname rather than relying on priority ordering alone.

Every field except the ones marked **required** may be omitted, in which
case `lambda-mapping.yml`'s default applies.

## config.mk

`lambda.env`/`lambda.yml` hold per-Lambda configuration - the values
that describe _this_ function. Tool-level settings that apply across
every project on a given machine or in a given shell - which AWS profile
or account to use, a DarkPAN resolver, and so on - don't belong there,
since `lambda.env` may be regenerated from `lambda.yml` at any time.

`config.mk` is an optional `make` fragment, read via `-include
config.mk` at the very top of `Makefile.mk`, before `lambda.env` is
loaded, for exactly this kind of machine- or shell-local override. `alr-builder
install` does not create one; if your project's `Makefile` was
bootstrapped with [CPAN::Maker::Bootstrapper](https://metacpan.org/pod/CPAN%3A%3AMaker%3A%3ABootstrapper), a default `config.mk` is
already there. Otherwise add it yourself:

    # config.mk
    AWS_PROFILE = my-profile
    AWS_ACCOUNT = 123456789012
    RESOLVER    = 02packages,https://cpan.example.com/orepan2

Because it loads first, anything set here is a default that `lambda.env`
and the environment can still override (`Makefile.mk` uses `?=` for the
values it reads). Keep it out of version control if it holds
machine-specific or credential-adjacent values - add it to `.gitignore`.

## lambda-mapping.yml

`lambda-mapping.yml` is an internal mapping used by the builder to
translate between the structured `lambda.yml` configuration and the
flat variables consumed by `Makefile.mk`.

It defines the environment variable associated with each YAML field,
its default value, whether it is required, and the trigger types to
which it applies. The same mapping is used by `check-env-file`,
automatic `lambda.env` generation, and `generate-yaml`.

**Projects normally should not modify this file.**

# WORKFLOW

The typical workflow for a new Lambda function:

1. **Scaffold the project**:

        alr-builder install --install-dir my-lambda
        cd my-lambda

2. **Verify your environment**:

        alr-builder check

3. **Implement your handler** - edit the generated
`lib/_App_/_Path_/Lambda/Handler.pm` and the `Event/*.pm` module for
your trigger type (or replace either with your own), and add their
dependencies to your distribution's prerequisites as you
introduce them.
4. **Configure the Lambda** - `alr-builder install` already wrote a
`lambda.yml` with `image.handler` and `trigger.type` set from the
`app-name`/`trigger-type` you gave it. Fill in any trigger-specific
required values it doesn't have a default for (e.g. `trigger.bucket` for
`s3-sqs`/`s3-direct`/`ses-s3`, `trigger.recipients` for `ses-s3`,
`trigger.topic_name` for `sns`,
`trigger.listener_arn` for `alb`), and adjust anything else - function
name, memory, timeout, schedule, and so on - as needed. Run `alr-builder
check-env-file` to confirm nothing required is still missing (see
["CONFIGURATION"](#configuration)).
5. **Make a CPAN distribution** - any tool will do. The builder looks in
`$(BUILDER_HOME)` for `$(DIST_NAME)-VERSION.tar.gz`, and uses the highest
version. `DIST_NAME` is the handler class with `-` in place of `::`, such
as `MyApp-Lambda-Handler-1.0.0.tar.gz` for `MyApp::Lambda::Handler`. The
tarball must have:

    - your handler, in `lib/`
    - a `META.json` that lists the modules that your code needs. With
    `Dist::Zilla`, use its `MetaJSON` plugin.

    The [tutorial](https://github.com/rlauer6/Amazon-Lambda-Runtime-Builder/blob/main/TUTORIAL.md) shows how to make one with
    [ExtUtils::MakeMaker](https://metacpan.org/pod/ExtUtils%3A%3AMakeMaker), which comes with Perl, and with
    [CPAN::Maker::Bootstrapper](https://metacpan.org/pod/CPAN%3A%3AMaker%3A%3ABootstrapper), which we recommend for a project that you will
    keep.

    Make the tarball again whenever you change your code. A build doesn't do that
    for you.

6. **Deploy** - provision the image, role, function, log group, and the event
source for your trigger type in one command:

        alr-builder build

7. **Test**:

        alr-builder run invoke            # or: test-streaming (Function URL)

8. **Deploy subsequent changes** to your code, `lambda.yml` or `policies`:

        alr-builder build

9. **Tear down** when finished:

        alr-builder teardown

## Phase 1 - Build the container image

The image requires a CPAN distribution tarball
(`$(DIST_NAME)-VERSION.tar.gz`) to already exist in `$(BUILDER_HOME)` - see
Workflow step 5.

The image is built in layers:

- **perl-lambda-base** - the runtime base image, containing the Perl
interpreter, the `bootstrap` entrypoint, the `plambda.pl` driver, and
all `Amazon::Lambda::Runtime` dependencies. The handler image is built
`FROM` this base. If it isn't on your machine, the first build creates it
from the `Dockerfile` that comes with `Amazon::Lambda::Runtime`. All of your
functions share it. See the `base-image` target.
- **platform (optional)** - a layer between the base and the handler,
for stable, infrequently-changing artifacts (data files, toolchains,
shared dependencies). Enabled by setting `PLATFORM_IMAGE` and providing a
`Dockerfile.platform`; see the `platform` target.
- **handler** - your distribution, installed on top with `cpm`.

The framework Dockerfile handles all of this. `alr-builder build` builds
the image. To build only the image:

    alr-builder run image

The builder stage installs your distribution and its prerequisites with
`cpm` (resolving through `RESOLVER` if a DarkPAN is configured), then the
final stage copies the installed tree onto `${PLATFORM_IMAGE}` (default
`perl-lambda-base:latest`). The handler is selected at build time by class
name:

    ARG HANDLER_CLASS="LambdaHandler"
    ENV LAMBDA_MODULE=${HANDLER_CLASS}
    ENTRYPOINT ["/usr/local/bin/bootstrap"]

`HANDLER_CLASS` is required (the build errors without it) and is passed
automatically from `lambda.env`. `ENV LAMBDA_MODULE` tells `bootstrap`
which handler class to load.

To reinstall modules that are also under active development - overriding
the versions resolved from CPAN/DarkPAN - list them (one bare
`Module@version` per line) in a `requires.reinstall` file in the project
root. When present it is copied into the build context and reinstalled in
a dedicated layer. Because that layer is otherwise cached, change
`CACHE_BUST` (or the file's contents) to force it to re-run.

## Phase 2 - Provision function and event source

`alr-builder build` is the single entry point. It runs the
`lambda-pipeline` target - adding live progress and a timestamped
build log at `.cache/<function-name>/build.log` - which:

1. builds the platform image first if `PLATFORM_IMAGE` is set and a
`Dockerfile.platform` is present;
2. dispatches on `TRIGGER_TYPE` to the matching per-type pipeline
(`lambda-sqs-pipeline`, `lambda-s3-pipeline`,
`lambda-eventbridge-pipeline`, `lambda-sns-pipeline`, or
`lambda-alb-pipeline`), each of which builds and pushes the image,
creates the IAM role and attaches policies, creates the function, applies
memory/timeout and the log-group retention policy, and wires the trigger;
3. builds and applies the `overlay` image last if `OVERLAY` is set.

The build pipeline is designed to be idempotent. Build state is
tracked by sentinel files under `.cache/$(FUNCTION_NAME)`, so
re-running skips work that is already done.

To deploy a code change and nothing else:

    alr-builder run update-function

This rebuilds the image, pushes to ECR using the image digest (never
`:latest`), and updates the function code - and, if `OVERLAY` is set,
rebuilds and re-applies the overlay.

## Phase 3 - Teardown

    alr-builder teardown

Runs the `lambda-teardown` target, which removes the local handler
Docker images, dispatches on `TRIGGER_TYPE` to the matching teardown,
removes the handler ECR repository, removes the overlay (if `OVERLAY` is
set), and deletes the CloudWatch log group.

Shared resources are treated conservatively. An SNS topic is **not**
deleted by default because it may have other subscribers, and an S3 bucket
is retained because it may contain application data. The platform ECR
repository has a separate lifecycle and is not removed by the normal
Lambda teardown.

## The policies files

Two mechanisms control the Lambda execution role's permissions:

- **Managed policies**

    The `policies` file autogenerated based on the trigger-type was
    created when you installed the project. This file lists AWS managed
    policy ARNs, one per line. For some trigger types specific policies
    are enabled by uncommenting the policy. Uncomment policies for your
    project requirements.

        # required - CloudWatch logging
        arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole

        # uncomment for SQS trigger
        # arn:aws:iam::aws:policy/service-role/AWSLambdaSQSQueueExecutionRole

        # uncomment for S3 read access
        # arn:aws:iam::aws:policy/AmazonS3ReadOnlyAccess

- **Inline custom policies**

    A `custom-policies.json` (`CUSTOM_POLICIES_FILE`) document, if
    present, is applied as an inline role policy named `custom-policies`. Use
    this to scope permissions to a specific bucket, queue, or topic ARN.

    Apply changes at any time with `alr-builder run update-policies` (managed +
    inline), or `update-managed-policies` / `update-inline-policies`
    individually.

    **Example `custom-policies.json` File**

        {
          "Version": "2012-10-17",
          "Statement": [
            {
              "Effect": "Allow",
              "Action": [
                "secretsmanager:GetSecretValue",
                "secretsmanager:DescribeSecret"
              ],
              "Resource": "arn:aws:secretsmanager:us-east-1:123456789012:secret:my-app/db-credentials-AbCdEf"
            }
          ]
        }

    To name the policy yourself, or to add more than one, use a list:

        [
          {
            "PolicyName": "read-secrets",
            "PolicyDocument": { "Version": "2012-10-17", "Statement": [ ... ] }
          }
        ]

_Note:_ Receiving an event from a service does not automatically grant
your handler permission to call that service's APIs. An S3 trigger allows
Lambda to invoke your function - it does not allow your function to read
or write S3 objects. Add the appropriate managed policy ARN to `policies`,
or scope a specific resource in `custom-policies.json`, then run
`alr-builder run update-policies`.

# MAKEFILE VARIABLES

For the per-trigger configuration values (queue settings, schedule, topic,
listener, and so on) see ["CONFIGURATION"](#configuration) and `lambda-mapping.yml`. The
variables below are tool-level or build-level and apply across trigger
types.

## Identity and image

- `HANDLER_CLASS`

    Perl handler **class** name (e.g. `LambdaHandler`), not a filename.
    Required - the build errors if unset.

- `TRIGGER_TYPE`

    Event source pattern: `sqs`, `s3-sqs`, `s3-direct`, `ses-s3`,
    `eventbridge`, `sns`, or
    `alb`. Required for `lambda-pipeline`/`lambda-teardown`.

- `REPO_NAME`

    ECR repository and local image name. Default: `$(FUNCTION_NAME)`.

- `FUNCTION_NAME`

    Lambda function name. Default: `lambda-handler`.

- `ROLE_NAME`

    IAM execution role name. Default: `$(FUNCTION_NAME)-role`.

- `AWS_PROFILE`

    AWS profile. Default: `default`.

- `REGION`

    AWS region. Default: `us-east-1`.

- `AWS_ACCOUNT`

    AWS account ID. Resolved automatically via `alr-helper get-account` if
    not set. Set it explicitly to avoid the STS call:

        export AWS_ACCOUNT=$(alr-helper get-account)

- `BUILDER_HOME`

    Directory searched for the distribution tarball. Default: the current
    directory.

- `DIST_NAME`

    Distribution name used to match the tarball. Default: `HANDLER_CLASS` as a
    distribution name, such as `MyApp-Lambda-Handler`, or `MODULE_NAME` if
    that is set.

- `DIST_TARBALL`

    The tarball to build. Default: the highest-versioned
    `$(DIST_NAME)-VERSION.tar.gz` in `$(BUILDER_HOME)`. Other tarballs, such as
    the `$(DIST_NAME)-VERSION-archive.tar.gz` that `make archive` creates, are
    ignored.

- `PAYLOAD`

    Payload file for `invoke`. Default: `payload-$(TRIGGER_TYPE).json` in
    your project, or a sample that comes with the builder.

## Build

- `RESOLVER`

    A DarkPAN for `cpm` to use when it builds the image, such as
    `02packages,https://cpan.example.com/orepan2`. `cpm` looks for a module
    there first, and then on CPAN. Default: unset (only CPAN).

- `PLATFORM_IMAGE`

    Platform layer image the handler image is built `FROM`. Default: the
    Dockerfile's own default, `perl-lambda-base:latest`. Without a
    `Dockerfile.platform`, this can be any image that has the runtime, such as
    one that your organization maintains.

- `BASE_DOCKERFILE`

    Your own `Dockerfile` for `perl-lambda-base`. Default: the one that comes
    with `Amazon::Lambda::Runtime`. It is only used when the image is built, and
    that image is shared by all of your functions.

- `PLATFORM_REPO`

    ECR repository for the image that `platform` builds. Default:
    `$(PLATFORM_IMAGE)`.

- `OVERLAY`

    Overlay image name. When set, `lambda-pipeline`/`update-function` build
    and apply an overlay image after the handler image.

- `BUILDER_IMAGE`

    Optional Debian-compatible base image for the build stage. Defaults to
    `debian:trixie-slim`. Use it for external package repositories or
    native development libraries unavailable in the default image. Its
    Perl ABI and architecture must match the runtime platform. Ensure the
    runtime platform contains any corresponding shared libraries.

- `EXTRA_BUILD_PACKAGES`

    Extra Debian packages installed in the builder stage (for XS modules that
    need build-time libraries, e.g. `libssl-dev`).

- `EXTRA_RUNTIME_PACKAGES`

    Extra Debian packages for the runtime layer (for XS modules that need
    shared libraries at run time).

- `CACHE_BUST`

    Any new value builds the image again and reinstalls the modules in
    `requires.reinstall`. You don't have to repeat it the next time.

- `NOCACHE`

    Passed through to `docker build`. Set it to `--no-cache` to build the
    image again without Docker's layer cache.

## Function configuration and logging

- `MEMORY`

    Function memory in MB. Default: `128`.

- `TIMEOUT`

    Function timeout in seconds. Default: `30`.

- `CONCURRENCY`

    Reserved concurrency. Default: `1`.

- `LOG_RETENTION`

    CloudWatch log-group retention in days. Default: `1`.

## Policies

- `POLICIES_FILE`

    File of AWS managed policy ARNs. Default: `policies`.

- `CUSTOM_POLICIES_FILE`

    Inline role-policy document. Default: `custom-policies.json`.

## Triggers

These are not in `lambda.yml`. Set them on the command line, for example
`alr-builder build CREATE_BUCKET=true`.

- `ALB_HOST`

    For `alb`, also match this host name. Default: any host.

- `CREATE_BUCKET`

    Set to `true` to create the bucket if it doesn't exist. The same as
    `--create-bucket`. Default: `false`.

- `CREATE_RULE_SET`

    For `ses-s3`, set to `true` to create a receipt rule set if none is
    active. Default: `false`.

- `RULE_SET_NAME`

    Name of the receipt rule set that `CREATE_RULE_SET` creates. Default:
    `inbound-mail`.

- `RULE_STATE`

    For `eventbridge`, the state of the rule: `ENABLED` or `DISABLED`.
    Default: `ENABLED`.

## Function URL / streaming

- `INVOKE_MODE`

    Lambda Function URL invoke mode. Default: `RESPONSE_STREAM`.

`test-streaming` needs a handler that returns a code reference for a
Function URL request. `alr-builder install --streaming` creates one.

# MAKEFILE TARGETS

Run a target with `alr-builder run`:

    alr-builder run update-function

## If you prefer make

The same targets work with `make -f Makefile.builder`, or with plain
`make` if your project's `Makefile` includes `project.mk`:

    make -f Makefile.builder update-function

You don't get the progress display or a log, and `lambda.env` must exist
and be current. `alr-builder` generates it from `lambda.yml`, but `make`
doesn't.

## Primary Targets

- `lambda-pipeline`

    Provision everything for the configured `TRIGGER_TYPE`: platform image
    (if applicable), handler image, ECR push, IAM role and policies, function,
    memory/timeout, log-group retention, the event-source wiring, and the
    overlay (if `OVERLAY` is set). `alr-builder build` runs this target.

- `lambda-teardown`

    Deprovision the function and its trigger-type infrastructure, remove the
    overlay (if set), and delete the log group. `alr-builder teardown` runs this
    target.

- `lambda-function`

    Create (or update) just the Lambda function from the pushed image - a
    component of the pipelines.

- `update-function`

    Deploy a code change: rebuild the image, push to ECR by digest, update the
    function code, and re-apply the overlay if `OVERLAY` is set.

- `invoke`

    Invoke the function with `$(PAYLOAD)` and print the response.

- `lambda-configuration` / `update-lambda-configuration`

    Apply (or force re-apply) the function's memory and timeout from
    `lambda.env`. `lambda-configuration` also ensures the log group and its
    retention policy exist.

- `update-policies`

    Re-attach all IAM policies - managed and inline. See
    `update-managed-policies` and `update-inline-policies` for the halves.
    `lambda-policies` attaches them only if that hasn't been done.

- `clean`

    Remove local sentinel files. AWS resources are not affected. `alr-builder
    clear-cache` runs this target.

## Per-trigger Pipelines

Each provisions the full stack for its trigger type and has a matching
teardown. `lambda-pipeline` dispatches to the right one based on
`TRIGGER_TYPE`; run one directly only if you want to bypass the dispatch.

    lambda-sqs-pipeline          / lambda-sqs-teardown
    lambda-s3-pipeline           / lambda-s3-teardown
    lambda-ses-pipeline          / lambda-ses-teardown
    lambda-eventbridge-pipeline  / lambda-eventbridge-teardown
    lambda-sns-pipeline          / lambda-sns-teardown
    lambda-alb-pipeline          / lambda-alb-teardown

## Event Trigger and Function URL Targets

- `lambda-sqs-trigger`

    Creates the SQS queue and DLQ and attaches the queue as an event source. A
    component of `lambda-sqs-pipeline`.

- `lambda-s3-trigger`

    Configures S3 bucket notifications to invoke the Lambda on `S3_EVENT`
    events (used by `s3-direct`; `s3-sqs` routes S3 notifications to the
    queue instead). The bucket's other notifications are kept.

- `lambda-sns-trigger`

    Subscribes the Lambda to the SNS topic (creating the topic and permission
    as needed).

- `lambda-eventbridge-trigger`

    Registers the Lambda as the target of the EventBridge rule.

- `enable-eventbridge-rule` / `disable-eventbridge-rule`

    Enables or disables the EventBridge rule without deleting infrastructure.

- `delete-eventbridge-rule`

    Removes targets and deletes the rule.

- `lambda-function-url`

    Creates a Lambda Function URL with `auth-type NONE` and
    `InvokeMode=$(INVOKE_MODE)`, and shows it. **Anyone who has the URL can use
    the function, and you pay for every request.** If it is not for everyone,
    your handler must check who is asking.

- `lambda-function-url-teardown`

    Deletes the Function URL and the permissions to use it. The function is not
    affected.

- `test-streaming`

    Invokes the Function URL with `curl -sN` to test streaming responses.

## Image Layer Targets

- `base-image`

    Rebuild `perl-lambda-base` on this machine, with the version of
    `Amazon::Lambda::Runtime` that you have installed or a later one, and
    Debian's current packages. Run it after you upgrade
    `Amazon::Lambda::Runtime`:

        alr-builder run base-image

    The next build of each function uses the new image. If your
    `Dockerfile.platform` is built `FROM` it, run the `platform` target too.

- `platform` / `platform-teardown`

    Build and push the platform layer image from `Dockerfile.platform`, then
    invalidate the handler-image sentinels so the next build picks it up.
    Platform teardown clears its local sentinels but deliberately retains the
    platform ECR repository and image; remove that repository manually when it
    is no longer needed.

- `overlay` / `overlay-teardown`

    Build an overlay image and update the Lambda function to it directly.
    Teardown deletes the overlay ECR repository and clears its sentinels.

- `log-group` / `log-group-teardown`

    Create the function's CloudWatch log group and set its retention policy
    (`LOG_RETENTION`); teardown deletes the log group. `log-group` is a
    dependency of `lambda-configuration`.

## Internal Targets

Called automatically as dependencies - you should not need to invoke these
directly:

`image` - builds the Docker image.
`tarball-validated` - verifies the tarball contains `HANDLER_CLASS`.
`ecr-repo` - creates the ECR repository (with lifecycle policy) if absent.
`deploy` - logs in to ECR and pushes the image.
`image-digest` - resolves the pushed image's digest.
`lambda-role` - creates the IAM execution role if absent.
`lambda-managed-policies` / `lambda-inline-policies` - attach managed and
inline policies.
`lambda-concurrency` - sets reserved concurrency via
`PutFunctionConcurrency`.
`lambda-sqs-response-types` - sets the SQS event source mapping's
`FunctionResponseTypes` from `PARTIAL_BATCH_RESPONSE`.
`policy-document` - generates the IAM assume-role trust policy JSON.
The image build also derives a `cpanfile` and Debian package list from the
distribution tarball on the fly.

# REQUIRED IAM PERMISSIONS

The `check` command verifies the following baseline permissions via
`SimulatePrincipalPolicy`.  They cover the common build-and-deploy path;
some trigger-specific features and teardown operations require additional
permissions listed below.

### ECR

    ecr:CreateRepository         ecr:DescribeRepositories
    ecr:GetAuthorizationToken    ecr:BatchCheckLayerAvailability
    ecr:PutImage                 ecr:InitiateLayerUpload
    ecr:UploadLayerPart          ecr:CompleteLayerUpload
    ecr:PutLifecyclePolicy       ecr:GetLifecyclePolicy

### IAM

    iam:GetRole                  iam:CreateRole
    iam:AttachRolePolicy         iam:PassRole
    iam:ListAttachedRolePolicies

**Note:** `iam:PassRole` is frequently overlooked. Its absence produces
a confusing `InvalidParameterValueException` stating the role cannot be
assumed by Lambda even though the role exists and appears correct.

### Lambda

    lambda:GetFunction              lambda:CreateFunction
    lambda:UpdateFunctionCode       lambda:UpdateFunctionConfiguration
    lambda:GetFunctionConfiguration lambda:InvokeFunction
    lambda:CreateEventSourceMapping lambda:ListEventSourceMappings
    lambda:GetPolicy                lambda:AddPermission
    lambda:RemovePermission         lambda:CreateFunctionUrlConfig
    lambda:GetFunctionUrlConfig     lambda:DeleteFunctionUrlConfig

### SQS / SNS / S3 / EventBridge / STS

    sqs:ListQueues                  sqs:CreateQueue
    sqs:GetQueueAttributes          sqs:SetQueueAttributes
    sns:ListTopics                  sns:CreateTopic
    sns:Subscribe                   sns:GetTopicAttributes
    s3:CreateBucket                 s3:ListAllMyBuckets
    s3:GetBucketNotification        s3:PutBucketNotification
    events:DescribeRule             events:PutRule
    events:PutTargets               events:RemoveTargets
    events:DeleteRule               events:EnableRule
    events:DisableRule
    sts:GetCallerIdentity

### Additional permissions (not verified by check)

Some features and teardown paths call APIs that `check` does not yet
simulate. You will need these in addition to the list above when the
corresponding feature is used:

- **CloudWatch Logs** (`log-group` / retention): `logs:CreateLogGroup`,
`logs:PutRetentionPolicy`, `logs:DescribeLogGroups`,
`logs:DeleteLogGroup`, `logs:DeleteRetentionPolicy`.
- **ALB triggers**: `elasticloadbalancing:*` for target groups and
listener rules (`CreateTargetGroup`, `RegisterTargets`, `CreateRule`,
`ModifyRule`, `DescribeTargetGroups`, `DescribeRules`, and their
`Delete`/`Deregister` counterparts).
- **Receiving mail** (`ses-s3`): `check` verifies the receipt rule and
bucket policy permissions for projects that use this trigger. With
`CREATE_RULE_SET=true` you also need `ses:CreateReceiptRuleSet` and
`ses:SetActiveReceiptRuleSet`.
- **Deleting old files** (`expire_days`): `check` verifies
`s3:GetLifecycleConfiguration` and `s3:PutLifecycleConfiguration` for
projects that use it.
- **Resources that remain**: `s3:ListBucket`,
`s3:GetLifecycleConfiguration`, `ses:DescribeActiveReceiptRuleSet`,
`route53:ListHostedZonesByName` and `route53:ListResourceRecordSets`. A
teardown works without them, but shows less.
- **DNS commands**: `route53:ListHostedZonesByName`,
`route53:ListResourceRecordSets` and `route53:ChangeResourceRecordSets`.
- **Inline custom policies** (`custom-policies.json`):
`iam:PutRolePolicy` and `iam:GetRolePolicy`.
- **Teardown**: `iam:DetachRolePolicy`, `iam:ListRolePolicies`,
`iam:DeleteRolePolicy` and `iam:DeleteRole`.
- **Reserved concurrency**: `lambda:PutFunctionConcurrency`.
- **Full lifecycle / teardown**: broader `sqs:*`, `sns:*`, and
`s3:*` operations (queue/subscription/notification deletion, attribute
reads) beyond the create-and-list actions above.

### Handler Runtime Permissions

`AWSLambdaBasicExecutionRole` covers CloudWatch logging only. Any AWS
APIs your handler calls directly need additional policies. `install`
writes a `policies` file pre-populated for your trigger type; for
anything a managed policy doesn't cover, or where you want tighter,
resource-scoped permissions, add a hand-written IAM policy document as
`custom-policies.json` and it's applied as an inline role policy
alongside the managed ones.

# SEE ALSO

[Amazon::Lambda::Runtime](https://metacpan.org/pod/Amazon%3A%3ALambda%3A%3ARuntime) - the runtime library your handler inherits from

[Amazon::Credentials](https://metacpan.org/pod/Amazon%3A%3ACredentials) - credential provider used for IAM permission checking

[Amazon::API::IAM](https://metacpan.org/pod/Amazon%3A%3AAPI%3A%3AIAM), [Amazon::API::STS](https://metacpan.org/pod/Amazon%3A%3AAPI%3A%3ASTS) - AWS API clients used by `check`

# AUTHOR

Rob Lauer - <rlauer@treasurersbriefcase.com>

# LICENSE

(c) Copyright 2019-2026 Robert C. Lauer. All rights reserved. This
module is free software. It may be used, redistributed and/or modified
under the same terms as Perl itself.
