# Release Notes - Amazon-Lambda-Runtime-Builder 1.8.0

This release adds support for receiving mail, functions in a VPC and direct
SQS triggers, and fixes many problems with builds and teardowns. It includes
everything from 1.7.0, which was never announced.

If you have projects that were made with an earlier version, read
[Upgrading](#upgrading) first.

## Requirements

- Perl 5.16 or later
- `Amazon::Lambda::Runtime` 2.3.0 or later
- Docker

To install it:

```
cpanm --mirror-only \
  --mirror https://cpan.openbedrock.net/orepan2 \
  --mirror https://cpan.metacpan.org \
  Amazon::Lambda::Runtime::Builder
```

You need both mirrors. The first one has
`Amazon::Lambda::Runtime::Builder` itself and the `Amazon::API::*` classes
that call AWS. The classes are generated from the AWS definitions and are not
on CPAN ([see why](https://metacpan.org/pod/Amazon::API#Why-aren%27t-all-AWS-services-included-in-the-distribution-or-available-on-CPAN%3F)).
Everything else comes from CPAN. You can [verify the signatures](https://cpan.openbedrock.net/signature/index.html)
of the classes before you install them.

## Changes that can affect your projects

| Change | What to do |
|---|---|
| Modules are installed from CPAN. They used to come from `cpan.openbedrock.net`. | If you use a module that isn't on CPAN, such as `Amazon::API::SQS`, set `RESOLVER` in `config.mk`. |
| An image has only the modules that your distribution requires. It used to get modules from your other functions too. | If a build or a function can't find a module, add it to your requirements. |
| A bucket notification is named `alrb-` and the name of the function. The next build renames the one you have. | Nothing. |
| AWS refuses a notification if its prefix overlaps with another one for the same event. A build used to delete the other one. | Give each function its own `trigger.prefix`. The build lists the bucket's other notifications. |
| Everything uses `region` from `lambda.yml`, or `us-east-1`, even if `AWS_REGION` is set. | Set `region` if you deploy somewhere else. |
| `lambda.env` wins over variables that are set in your shell. | Use `alr-builder build VAR=value` to override it. |
| A build applies changed settings to the schedule, queue, bucket and ALB rule. Changes used to be ignored. | Check that `lambda.yml` says what you want. |
| A teardown returns an error if a step failed. | Check scripts that run it. |
| `role.profile`, `attach-policies-from-profile`, `--input` and `--cache` are removed. They did nothing, or had not been used since 1.5.2. | Remove them. |

## New

### Triggers and settings

- **Mail:** the `ses-s3` trigger runs your function for each message that SES
  receives. The build creates the receipt rule and shows you which MX record
  the domain needs.
- **SQS:** the `sqs` trigger uses a queue without a bucket.
- **VPC:** `lambda.vpc.subnet_ids` and `lambda.vpc.security_group_ids` connect
  a function to your VPC, with any trigger.
- **Deleting old files:** `trigger.expire_days` has S3 delete files after a
  number of days.
- **ALB:** `trigger.host` limits a rule to one host name.
- **DNS in another account:** `route53.profile`, or `--route53-profile`, is
  the AWS profile for it.

### Commands

- `alr-builder run` runs any target, such as `invoke`, with the same progress
  and log as a build. Without a target it lists them. Your project no longer
  needs a `Makefile`.
- `alr-builder clear-cache` forgets what was built. It doesn't change AWS.
- `alr-builder show-deployment` supports every trigger. It also shows what
  would be left after a teardown, and so does the teardown itself.
- `alr-helper` has commands for SES, Route 53 and S3 lifecycle rules.

### Images

- The first build creates the base image, `perl-lambda-base`, if it isn't on
  your machine. `alr-builder run base-image` rebuilds it.
- `BUILDER_IMAGE` and `BASE_DOCKERFILE` let you use your own images.

### Projects

- `install` creates only the files that the trigger needs, shows them, and
  never replaces a file that you may have changed unless you use `--force`.
- You can make the distribution with any tool. The guide shows how to do it
  with `ExtUtils::MakeMaker` and with `CPAN::Maker::Bootstrapper`.
- `GETTING-STARTED.md` is included.

## Fixed

### Triggers

- **S3:** a build replaced all of the notifications of the bucket, and a
  teardown deleted them all. Now only the function's own is changed.
- **S3:** the handler that `install` creates could not find files with a space
  or other special characters in the name. It carried on as if they were
  empty.
- **S3 with SQS:** a project without a prefix could not be built.
- **SNS:** the trigger could not be deployed.
- **ALB:** a new project did not work. Query parameters are decoded as UTF-8
  now.
- **Function URL:** `lambda-function-url` could not create a public URL.

### Builds

- The image was not built again if you changed a build variable,
  `requires.reinstall` or the base image, or used `NOCACHE` or `CACHE_BUST`.
- If `docker build` failed, the last image was deployed and the build
  succeeded.
- Setting `RESOLVER` made the build fail.
- Other tarballs in the project directory could be used by mistake.
- If a function failed to start or update, the build did not notice.

### Teardowns

- A subscription, an ALB rule and a target group were left behind if you had
  cleared the cache.
- An SNS teardown did not delete the function, the role and the repository.
- Inline policies are deleted, so that the role can be deleted too.

### Permissions

`alr-builder check` and the documentation had the wrong names for two S3
permissions. If you wrote a policy from them, use `s3:ListAllMyBuckets`,
`s3:GetBucketNotification` and `s3:PutBucketNotification`.

## Upgrading

1. Install this version, then rebuild the base image. A build doesn't replace
   one that you already have:

   ```
   alr-builder run base-image
   ```

2. Read the release notes of `Amazon::Lambda::Runtime` 2.3.0. Some handlers
   have to be changed.

3. If a function handles S3 events, change how it gets the name of the file.
   `install` does this in new projects but doesn't change your handler:

   ```perl
   use Amazon::Lambda::Runtime::Util qw(s3_object_key);

   my $key = s3_object_key($s3_record);
   ```

4. The ALB handler that `install` used to create did not work. If you use it,
   create a new project in another directory and start from its handler:

   ```
   alr-builder install --install-dir /tmp/example MyApp alb
   ```

   If you wrote your own handler, check that it decodes the query as UTF-8:
   `from_utf8( uri_unescape($value) )`, with `from_utf8` from
   `Amazon::Lambda::Runtime::Util`.

5. Make the distribution, then run `alr-builder build`. The first build of
   each project runs most of its steps again and builds a new image.
