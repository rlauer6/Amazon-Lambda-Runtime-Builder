#-*- mode: makefile; -*-
ALR_BUILDER = Makefile.builder

lambda-clean:
	$(MAKE) -f $(ALR_BUILDER) clean

deploy: $(TARBALL)
	$(MAKE) -f $(ALR_BUILDER) deploy

lambda-function:
	$(MAKE) -f $(ALR_BUILDER) lambda-function

update-function: lambda-function
	$(MAKE) -f $(ALR_BUILDER) update-function

lambda-sqs-pipeline:
	$(MAKE) -f $(ALR_BUILDER) lambda-sqs-pipeline

lambda-eventbridge-pipeline:
	$(MAKE) -f $(ALR_BUILDER) lambda-eventbridge-pipeline

enable-eventbridge-rule:
	$(MAKE) -f $(ALR_BUILDER) enable-eventbridge-rule

disable-eventbridge-rule:
	$(MAKE) -f $(ALR_BUILDER) disable-eventbridge-rule

delete-eventbridge-rule:
	$(MAKE) -f $(ALR_BUILDER) delete-eventbridge-rule

lambda-teardown:
	$(MAKE) -f $(ALR_BUILDER) lambda-teardown

lambda-sqs-teardown:
	$(MAKE) -f $(ALR_BUILDER) lambda-sqs-teardown

lambda-eventbridge-teardown:
	$(MAKE) -f $(ALR_BUILDER) lambda-eventbridge-teardown

lambda-pipeline:
	$(MAKE) -f $(ALR_BUILDER) lambda-pipeline

update-lambda-configuration:
	$(MAKE) -f $(ALR_BUILDER) update-lambda-configuration

lambda-s3-pipeline:
	$(MAKE) -f $(ALR_BUILDER) lambda-s3-pipeline

lambda-s3-teardown:
	$(MAKE) -f $(ALR_BUILDER) lambda-s3-teardown

lambda-ses-pipeline:
	$(MAKE) -f $(ALR_BUILDER) lambda-ses-pipeline

lambda-ses-teardown:
	$(MAKE) -f $(ALR_BUILDER) lambda-ses-teardown

lambda-sns-pipeline:
	$(MAKE) -f $(ALR_BUILDER) lambda-sns-pipeline

lambda-sns-teardown:
	$(MAKE) -f $(ALR_BUILDER) lambda-sns-teardown

update-policies:
	$(MAKE) -f $(ALR_BUILDER) update-policies

update-managed-policies:
	$(MAKE) -f $(ALR_BUILDER) update-managed-policies

update-inline-policies:
	$(MAKE) -f $(ALR_BUILDER) update-inline-policies

lambda-managed-policies:
	$(MAKE) -f $(ALR_BUILDER) lambda-managed-policies

lambda-inline-policies:
	$(MAKE) -f $(ALR_BUILDER) lambda-inline-policies

lambda-alb-pipeline:
	$(MAKE) -f $(ALR_BUILDER) lambda-alb-pipeline

lambda-alb-teardown:
	$(MAKE) -f $(ALR_BUILDER) lambda-alb-teardown

overlay:
	$(MAKE) -f $(ALR_BUILDER) overlay

overlay-teardown:
	$(MAKE) -f $(ALR_BUILDER) overlay-teardown

platform:
	$(MAKE) -f $(ALR_BUILDER) platform

platform-teardown:
	$(MAKE) -f $(ALR_BUILDER) platform-teardown

log-group:
	$(MAKE) -f $(ALR_BUILDER) log-group

log-group-teardown:
	$(MAKE) -f $(ALR_BUILDER) log-group-teardown

docker-image-teardown:
	$(MAKE) -f $(ALR_BUILDER) docker-image-teardown

lambda-function-url:
	$(MAKE) -f $(ALR_BUILDER) lambda-function-url

lambda-function-url-teardown:
	$(MAKE) -f $(ALR_BUILDER) lambda-function-url-teardown

test-streaming:
	$(MAKE) -f $(ALR_BUILDER) test-streaming
