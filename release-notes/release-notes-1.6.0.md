# Release Notes — Amazon::Lambda::Runtime::Builder 1.6.0

## Overview

This release significantly overhauls the `install` command, adds a
`show-deployment` command for inspecting live deployments, improves
teardown by removing local Docker images, hardens the build pipeline's
sentinel-file handling, and bumps all Amazon::API dependencies to their
current versions.

---

## New Features

### Redesigned `install` Command

The `install` command has been substantially refactored and made more
capable:

- Accepts a `project-name` argument and normalizes it to the
  `ProjectName-Lambda-Handler` / `ProjectName::Lambda::Handler`
  convention automatically, so users no longer need to supply the
  full module name.
- Accepts an optional `trigger-type` argument and one or more
  `service:ro|full` permission specifications on the command line,
  replacing the need to manually edit the generated `policies` file
  for common service access patterns.
- Generates a ready-to-use `lambda.yml` (replacing `lambda.yaml`)
  pre-populated for the selected trigger type, including
  `image.handler` and `lambda.name` derived from the project name.
- Displays an installation summary and prompts for confirmation
  before writing files (bypassed with `--force`).
- New CLI options: `--bucket-name`, `--queue-name`, `--topic-name`,
  `--alb-path`, and `--create-bucket`.

### `show-deployment` Command

A new `alr-builder show-deployment` command reads the build cache and
displays a structured summary of a live deployment — function
configuration, IAM role, ECR image, CloudWatch log group, and
trigger-specific details (currently `s3-direct` and `s3-sqs`). Use
`--json` for machine-readable output.

### Docker Image Teardown

The `lambda-teardown` make target now removes local Docker images for
the handler (and ECR-tagged image) as the first teardown step, via
a new `docker-image-teardown` target exposed in both `Makefile.mk`
and `builder.mk`. A new `alr-helper delete-docker-image` command
supports this.

### S3 Bucket Deletion

`alr-helper delete-bucket` is now available to remove an S3 bucket
after teardown when the bucket is no longer needed.

---

## Changes and Improvements

### Configuration File Renamed: `lambda.yaml` → `lambda.yml`

The canonical project configuration file is now `lambda.yml`.
The builder still recognizes the legacy `.yaml` extension for
backwards compatibility.

### Sentinel Files Now Store API Responses

Build pipeline sentinel files (for `lambda-s3-trigger`,
`lambda-s3-permission`, `lambda-sqs-trigger`, `lambda-sqs-permission`,
`lambda-concurrency`, `sqs-queue`, `sqs-dlq`, `sqs-queue-redrive`,
`sqs-queue-policy`, `log-group`, and `lambda-inline-policies`) now
store the actual AWS API response rather than a simple placeholder
string. This is required by `show-deployment` and improves
debuggability.

### Generated Project Templates

All shared handler and event templates (`Handler.pm.tmpl`,
`S3.pm.tmpl`, `SQS.pm.tmpl`, `SNS.pm.tmpl`, `ALB.pm.tmpl`,
`EventBridge.pm.tmpl`) now:

- Use `@module_name@` (replacing `@app_name@`) and `@project_name@`
  as template tokens.
- Include a `$VERSION` variable set to `@PACKAGE_VERSION@` at
  install time.
- Are installed under `Handler/Event/` rather than `Lambda/Event/`.

The `S3.pm.tmpl` event stub corrects the S3 method call from
`get_obj` to `get_object`.

### `lambda-mapping.yml` Updated (version 1.5)

New top-level mapping fields: `role.profile`, `policies.managed_file`,
`policies.custom_file`, and `region` (defaulting to `us-east-1`). The
ALB `trigger.priority` default is changed from `10` to `999`.

### Dependency Updates

All `Amazon::API::*` service client modules bumped to `1.43.90`;
`Amazon::API` itself to `2.8.0`; `Amazon::Credentials` to `2.0.0`.
`Carp::Always` has been removed as a dependency.

### Error Handling Improvements

- `_handle_return` in `Helper.pm` now recognises `"does not exist"`
  in AWS error messages as a `not-found` condition.
- `cmd_sqs_delete_queue` tolerates the case where the queue is
  already gone.
- `cmd_lambda_list_eventsource_mappings` returns an empty mapping
  list (rather than dying) when the source queue does not exist,
  and supports a `filter=` parameter.
- `Policies.pm::write_policies` now returns the output filename.

### Documentation

`README.md` and `TUTORIAL.md` are substantially updated to reflect
the new `install` interface, `lambda.yml` naming, and the revised
teardown behaviour (Docker images removed; S3 bucket and SNS topic
retained by design). The tutorial has been simplified and now shows
the single-command scaffold workflow.

---

## Build System Changes

The build system has been updated by `CPAN::Maker::Bootstrapper`;
notable changes include separate `cpanfile.runtime` and
`test-requires.cpanfile` generation, a `provides` target that filters
test-only dependencies, improved `local/.installed` sentinel tracking,
and a new `bootstrap.mk` include. The `extra-files` target now
validates all extra files are tracked in git before packaging. The
project's own `install` target switches from `cpanm` to `cpm`.

---

## Commit Message

```
Overhaul install UX, add show-deployment command, harden teardown
with Docker image cleanup, and update Amazon::API dependencies.
```
