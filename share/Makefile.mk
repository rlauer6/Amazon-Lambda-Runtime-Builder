#-*- mode: makefile; -*-

SHELL := /bin/bash

.SHELLFLAGS := -ec

# The makefile that you ran. A recipe that runs make must use it, because
# the project's own Makefile may not have our targets, or not exist. Write
# $(MAKE) in the recipe, or make does not know that it runs make.
ALRB_MAKEFILE := $(firstword $(MAKEFILE_LIST))

-include config.mk

LAMBDA_ENV  ?= lambda.env
LAMBDA_YAML ?= lambda.yml

NEEDS_LAMBDA_ENV := $(filter-out clean help,$(MAKECMDGOALS))

ifneq ($(NEEDS_LAMBDA_ENV),)
ifeq ($(wildcard $(LAMBDA_ENV)),)
  $(error $(LAMBDA_ENV) not found. \
    Run 'alr-builder check-env-file' to generate it from $(LAMBDA_YAML), \
    or copy an example $(LAMBDA_ENV) into this directory and edit it)
endif
endif

-include $(LAMBDA_ENV)

FRAMEWORK_DIR ?= $(shell perl -MFile::ShareDir=dist_dir -e 'print dist_dir("Amazon-Lambda-Runtime-Builder")')

include $(FRAMEWORK_DIR)/help.mk

REPO_NAME     ?= $(FUNCTION_NAME)
ROLE_NAME     ?= $(FUNCTION_NAME)-role
TRIGGER_TYPE  := $(strip $(TRIGGER_TYPE))
AWS_PROFILE   ?= default
REGION        ?= us-east-1

# alr-helper and the AWS modules take the region from the environment
export AWS_REGION         := $(strip $(REGION))
export AWS_DEFAULT_REGION := $(AWS_REGION)

# Lambda does not accept an image with the provenance data that some
# versions of docker add
export BUILDX_NO_DEFAULT_ATTESTATIONS := 1

AWS_ACCOUNT   ?= $(shell alr-helper get-account)
NOCACHE       ?=
TIMEOUT       ?= 30
BUILDER_HOME  ?= $(CURDIR)
CACHE_DIR     := $(BUILDER_HOME)/.cache/$(FUNCTION_NAME)
NO_ECHO       ?= @
DIST_NAME     ?= $(subst ::,-,$(or $(MODULE_NAME),$(HANDLER_CLASS)))

# The highest version of NAME-VERSION.tar.gz. Other tarballs may have
# similar names, such as the NAME-VERSION-archive.tar.gz that `make archive`
# creates.
DIST_TARBALL  ?= $(shell ls $(BUILDER_HOME)/$(DIST_NAME)-*.tar.gz 2>/dev/null | \
    grep -E '/$(DIST_NAME)-v?[0-9][0-9._]*(-TRIAL[0-9]*)?[.]tar[.]gz$$' | sort -V | tail -1)

PAYLOAD ?= $(firstword $(wildcard payload-$(TRIGGER_TYPE).json) \
                       $(wildcard $(FRAMEWORK_DIR)/payload-$(TRIGGER_TYPE).json) \
                       payload.json)

# Used when BUILDING Perl XS based modules that require additional
# libraries (ex: libssl-dev, etc)
BUILDER_IMAGE          ?= debian:trixie-slim
EXTRA_BUILD_PACKAGES   ?=

# Used when USING Perl XS based modules that require additional
# libraries (ex: libssl, etc)
EXTRA_RUNTIME_PACKAGES ?=

# A DarkPAN to use before CPAN (ex: 02packages,https://cpan.example.com/orepan2)
RESOLVER               ?=
PLATFORM_IMAGE         ?=
LOG_RETENTION          ?= 1

# NOCACHE builds the image once each time you run make, although a pipeline
# runs make more than once
ifndef ALRB_RUN_ID
export ALRB_RUN_ID := $(shell echo $$(date +%s)-$$$$)
endif

NEEDS_TARBALL := $(filter-out clean help,$(MAKECMDGOALS))

ifeq ($(HANDLER_CLASS),)
  $(error You must specify the HANDLER_CLASS)
endif

ifneq ($(NEEDS_TARBALL),)
ifeq ($(DIST_TARBALL),)
  $(error No tarball named $(DIST_NAME)-VERSION.tar.gz found in $(BUILDER_HOME) - make your distribution first, or set DIST_TARBALL)
endif
endif

lambda-policies:            $(CACHE_DIR)/lambda-policies ## attach IAM policies to execution role
lambda-function:            $(CACHE_DIR)/lambda-function ## create Lambda function (builds image if needed)
lambda-role:                $(CACHE_DIR)/lambda-role ## create IAM execution role
ecr-repo:                   $(CACHE_DIR)/ecr-repo ## provision ECR repository with lifecycle policy
deploy:                     $(CACHE_DIR)/deploy ## push image to ECR and tag as latest
image:                      $(CACHE_DIR)/image ## build Docker image from distribution tarball
lambda-s3-trigger:          $(CACHE_DIR)/lambda-s3-trigger ## configure S3 bucket notifications (s3-direct)
lambda-sqs-trigger:         $(CACHE_DIR)/lambda-sqs-trigger ## create SQS queue + DLQ, attach as event source
lambda-eventbridge-trigger: $(CACHE_DIR)/lambda-eventbridge-trigger ## register Lambda as EventBridge rule target
lambda-sns-trigger:         $(CACHE_DIR)/lambda-sns-trigger ## subscribe Lambda to the SNS topic
lambda-function-url:        $(CACHE_DIR)/lambda-function-url ## create Lambda Function URL (streaming)
tarball-validated:          $(CACHE_DIR)/tarball-validated ## verify handler class is present in the tarball
lambda-managed-policies:    $(CACHE_DIR)/lambda-managed-policies ## attach AWS managed IAM policies to the role
lambda-inline-policies:     $(CACHE_DIR)/lambda-inline-policies ## attach inline IAM policies to the role

update-function:            lambda-function ## update Lambda function code to latest image
ifneq ($(OVERLAY),)
	$(NO_ECHO)rm -f $(CACHE_DIR)/overlay && $(MAKE) -f $(ALRB_MAKEFILE) overlay
endif

$(CACHE_DIR):
	mkdir -p $(CACHE_DIR)

########################################################################
# generate cpanfile from tarball META.json (runtime + configure prereqs)
########################################################################
$(CACHE_DIR)/cpanfile: $(DIST_TARBALL) | $(CACHE_DIR)
	$(NO_ECHO)alr-helper report-step $@ start; \
	alr-helper create-cpanfile --tarball $(DIST_TARBALL) > $@.tmp || { \
	  rm -f $@.tmp; \
	  alr-helper report-step $@ done fail; \
	  exit 1; \
	}; \
	mv $@.tmp $@; \
	alr-helper report-step $@ done ok

########################################################################
# generate debian-packages from cpanfile via cpan-sysdeps
# falls back to empty file if cpan-sysdeps is not available
########################################################################
$(CACHE_DIR)/debian-packages: $(CACHE_DIR)/cpanfile
	$(NO_ECHO)if command -v cpan-sysdeps > /dev/null 2>&1; then \
	  alr-helper report-step $@ start; \
	  cpan-sysdeps find-deps --cpanfile $< > $@.tmp || { \
	    rm -f $@.tmp; \
	    alr-helper report-step $@ done fail; \
	    exit 1; \
	  }; \
	  mv $@.tmp $@; \
	  alr-helper report-step $@ done ok; \
	else \
	  touch $@; \
	fi

########################################################################
# validate tarball contains LambdaHandler.pm before building image
########################################################################
$(CACHE_DIR)/tarball-validated: $(DIST_TARBALL) | $(CACHE_DIR)
	$(NO_ECHO)alr-helper report-step $@ start; \
	module_path=$$(echo $(HANDLER_CLASS) | sed -e 's/::/\//g'); \
	alr-helper --tarball $(DIST_TARBALL) check "lib/$${module_path}.pm" || { \
	  echo "ERROR: $(HANDLER_CLASS) not found in $(DIST_TARBALL)" >&2; \
	  alr-helper report-step $@ done fail; \
	  exit 1; \
	}; \
	touch $@ && chmod 444 $@; \
	alr-helper report-step $@ done ok

########################################################################
# What the image is built from, except for the tarball. This always runs,
# but the file is only replaced if something is different.
#
# CACHE_BUST and NOCACHE are requests. The last ones are kept, so leaving
# them out the next time is not a difference.
########################################################################
.PHONY: FORCE
FORCE:

########################################################################
# The settings of a step. Set SETTINGS for step.settings to the variables
# that the step uses, and make the step depend on step.settings. The file
# is only replaced if a setting is different, and then the step runs again.
#
# The last settings are in step.settings.previous. There are none the
# first time, or after "clean".
########################################################################
$(CACHE_DIR)/%.settings: FORCE | $(CACHE_DIR)
	$(NO_ECHO)printf '%s\n' '$(subst ','\'',$(SETTINGS))' > $@.tmp; \
	if cmp -s $@.tmp $@; then \
	  rm -f $@.tmp; \
	else \
	  test ! -e $@ || mv -f $@ $@.previous; \
	  mv -f $@.tmp $@; \
	fi

BASE_IMAGE := perl-lambda-base:latest
IMAGE_BASE  = $(or $(strip $(PLATFORM_IMAGE)),$(BASE_IMAGE))

$(CACHE_DIR)/image-inputs: FORCE | $(CACHE_DIR) $(if $(filter $(BASE_IMAGE) $(BASE_IMAGE:%:latest=%),$(IMAGE_BASE)),base-image-exists)
	$(NO_ECHO)last() { sed -n "s/^$$1=//p" $@ 2>/dev/null || true; }; \
	checksum() { test ! -e "$$1" || cksum < "$$1"; }; \
	cache_bust="$(CACHE_BUST)"; \
	nocache="$(if $(strip $(NOCACHE)),$(ALRB_RUN_ID))"; \
	{ \
	  echo "HANDLER_CLASS=$(HANDLER_CLASS)"; \
	  echo "BUILDER_IMAGE=$(BUILDER_IMAGE)"; \
	  echo "EXTRA_BUILD_PACKAGES=$(EXTRA_BUILD_PACKAGES)"; \
	  echo "EXTRA_RUNTIME_PACKAGES=$(EXTRA_RUNTIME_PACKAGES)"; \
	  echo "RESOLVER=$(RESOLVER)"; \
	  echo "IMAGE_BASE=$(IMAGE_BASE) $$(docker image inspect -f '{{.Id}}' $(IMAGE_BASE) 2>/dev/null || true)"; \
	  echo "Dockerfile=$$(checksum $(FRAMEWORK_DIR)/Dockerfile)"; \
	  echo "requires.reinstall=$$(checksum requires.reinstall)"; \
	  echo "CACHE_BUST=$${cache_bust:-$$(last CACHE_BUST)}"; \
	  echo "NOCACHE=$${nocache:-$$(last NOCACHE)}"; \
	} > $@.tmp; \
	if cmp -s $@.tmp $@; then rm -f $@.tmp; else mv -f $@.tmp $@; fi

########################################################################
# create Docker image
########################################################################
$(CACHE_DIR)/image: \
    $(CACHE_DIR)/image-inputs \
    $(CACHE_DIR)/cpanfile \
    $(DIST_TARBALL) \
    $(CACHE_DIR)/debian-packages \
    $(CACHE_DIR)/tarball-validated | $(CACHE_DIR)
	$(NO_ECHO)alr-helper report-step $@ start; \
	test -e $@ && chmod -f 644 $@; \
	buildctx=$$(mktemp -d); trap 'rm -rf $$buildctx' EXIT; \
	cp $(FRAMEWORK_DIR)/Dockerfile $$buildctx/; \
	cp $(CACHE_DIR)/cpanfile $$buildctx/; \
	cp $(DIST_TARBALL) $$buildctx/; \
        test -e requires.reinstall && cp requires.reinstall $$buildctx/; \
	cache_bust="$$(sed -n 's/^CACHE_BUST=//p' $(CACHE_DIR)/image-inputs)"; \
	alr-helper report-step $@ docker-build start; \
	docker build $(NOCACHE) \
	  --build-arg DIST_TARBALL=$$(basename $(DIST_TARBALL)) \
	  --build-arg CACHE_BUST="$$cache_bust" \
	  --build-arg HANDLER_CLASS=$(HANDLER_CLASS) \
	  --build-arg BUILDER_IMAGE="$(BUILDER_IMAGE)" \
	  --build-arg EXTRA_BUILD_PACKAGES="$(EXTRA_BUILD_PACKAGES)" \
	  --build-arg EXTRA_RUNTIME_PACKAGES="$(EXTRA_RUNTIME_PACKAGES)" \
	  $$(test -n "$(PLATFORM_IMAGE)" && echo "--build-arg PLATFORM_IMAGE=$(PLATFORM_IMAGE)") \
	  --build-arg RESOLVER="$(RESOLVER)" \
	  -f $$buildctx/Dockerfile -t $(REPO_NAME) $$buildctx 2>&1 || { \
	    rm -f $@; \
	    alr-helper report-step $@ docker-build fail; \
	    exit 1; \
	  }; \
	alr-helper report-step $@ docker-build ok; \
	docker inspect $(REPO_NAME):latest > $@ && chmod 444 $@ || { rm -f $@; exit 1; }; \
	alr-helper report-step $@ docker-inspect ok; \
	alr-helper report-step $@ done ok


include $(FRAMEWORK_DIR)/ecr-create-repo.mk

########################################################################
# push image to ECR repository
########################################################################
$(CACHE_DIR)/deploy: $(CACHE_DIR)/ecr-repo $(CACHE_DIR)/image | $(CACHE_DIR)
	$(NO_ECHO)alr-helper report-step $@ start; \
	chmod -f 644 $@ 2>/dev/null || true; \
	URI="$$(cat $(CACHE_DIR)/ecr-repo)"; \
	alr-helper --report-step $@ ecr-login $$URI; \
	docker tag $(REPO_NAME):latest $$URI:latest; \
	alr-helper report-step $@ docker-tag ok; \
	alr-helper report-step $@ docker-push start; \
	docker push $$URI:latest > $@ && chmod 444 $@ || { rm -f $@; exit 1; }; \
	alr-helper report-step $@ docker-push ok; \
	alr-helper report-step $@ done ok

########################################################################
# create Lambda role & policy
########################################################################

$(CACHE_DIR)/policy-document: | $(CACHE_DIR)
	$(NO_ECHO)alr-helper report-step $@ start; \
	chmod -f 644 $@ || true; \
	alr-helper --report-step $@ create-assume-policy lambda.amazonaws.com > $@ && \
	chmod 444 $@ || { rm -f $@; exit 1; }; \
	alr-helper report-step $@ done ok

$(CACHE_DIR)/lambda-role: $(CACHE_DIR)/policy-document | $(CACHE_DIR)
	$(NO_ECHO)alr-helper report-step $@ start; \
	chmod -f 644 $@ 2>/dev/null || true; \
	if alr-helper --report-step $@ get-role $(ROLE_NAME) > $@ 2>/dev/null; then \
	  echo "role $(ROLE_NAME) already exists"; \
	  chmod 444 $@; \
	else \
	  alr-helper --report-step $@ create-role $(ROLE_NAME) $< > $@ && chmod 444 $@ || { rm -f $@; exit 1; }; \
	fi; \
	alr-helper report-step $@ done ok

POLICIES_FILE        ?= policies
CUSTOM_POLICIES_FILE ?= custom-policies.json

# The VPC is optional; both ID lists are required if configured.
ifneq ($(filter-out undefined,$(origin VPC_SUBNET_IDS) $(origin VPC_SECURITY_GROUP_IDS)),)
ifeq ($(strip $(VPC_SUBNET_IDS)),)
  $(error VPC_SUBNET_IDS must contain at least one subnet ID)
endif
ifeq ($(strip $(VPC_SECURITY_GROUP_IDS)),)
  $(error VPC_SECURITY_GROUP_IDS must contain at least one security group ID)
endif
VPC_ARGS = 'vpc-config:subnet-ids:@$(VPC_SUBNET_IDS)' 'vpc-config:security-group-ids:@$(VPC_SECURITY_GROUP_IDS)'
VPC_POLICY = arn:aws:iam::aws:policy/service-role/AWSLambdaVPCAccessExecutionRole
VPC_WAIT ?= 300
VPC_WAIT_ARG = --wait $(VPC_WAIT)
VPC_POLICY_PREREQ = $(LAMBDA_ENV)

# Do not wire a new event source to a function before its VPC is ready.
$(CACHE_DIR)/lambda-sqs-trigger \
$(CACHE_DIR)/lambda-sns-trigger \
$(CACHE_DIR)/lambda-eventbridge-trigger \
$(CACHE_DIR)/alb-target-group-registration: $(CACHE_DIR)/lambda-configuration
endif

ATTACH_POLICIES_CMD = alr-helper attach-policy $(ROLE_NAME) $(POLICIES_FILE) $(VPC_POLICY)
POLICIES_PREREQ     = $(POLICIES_FILE) $(VPC_POLICY_PREREQ)

$(CACHE_DIR)/lambda-managed-policies: $(CACHE_DIR)/lambda-role $(POLICIES_PREREQ) | $(CACHE_DIR)
	$(NO_ECHO)alr-helper report-step $@ start; \
	chmod -f 644 $@ 2>/dev/null || true; \
	policies=$$(mktemp); trap 'rm -f $$policies' EXIT; \
	$(ATTACH_POLICIES_CMD) --report-step $@ > $$policies && cp $$policies $@ && chmod 444 $@ || { rm -f $@; exit 1; }; \
	alr-helper report-step $@ done ok;


$(CACHE_DIR)/lambda-inline-policies: \
    $(CACHE_DIR)/lambda-role \
    $(wildcard $(CUSTOM_POLICIES_FILE)) | $(CACHE_DIR)
	$(NO_ECHO)alr-helper report-step $@ start; \
	chmod -f 644 $@ 2>/dev/null || true; \
	if [[ -e "$(CUSTOM_POLICIES_FILE)" ]]; then \
	    alr-helper --report-step $@ put-role-policies \
	        role-name:$(ROLE_NAME) \
	        policy-document:file://$(CUSTOM_POLICIES_FILE) > $@ \
	        || { rm -f $@; exit 1; }; \
	else \
	    echo '[]' > $@; \
	fi; \
	chmod 444 $@; \
	alr-helper report-step $@ done ok

$(CACHE_DIR)/lambda-policies: $(CACHE_DIR)/lambda-managed-policies $(CACHE_DIR)/lambda-inline-policies | $(CACHE_DIR)
	$(NO_ECHO)touch $@ && chmod 444 $@

.PHONY: update-managed-policies
update-managed-policies: $(POLICIES_PREREQ) ## re-attach AWS managed IAM policies
	$(NO_ECHO)alr-helper report-step $@ start; \
	chmod -f 644 $(CACHE_DIR)/lambda-managed-policies 2>/dev/null || true; \
	rm -f $(CACHE_DIR)/lambda-managed-policies; \
	$(MAKE) -f $(ALRB_MAKEFILE) $(CACHE_DIR)/lambda-managed-policies; \
	alr-helper report-step $@ done ok

.PHONY: update-inline-policies
update-inline-policies: ## re-apply custom inline IAM policies from $(CUSTOM_POLICIES_FILE)
	$(NO_ECHO)alr-helper report-step $@ start; \
	chmod -f 644 $(CACHE_DIR)/lambda-inline-policies 2>/dev/null || true; \
	rm -f $(CACHE_DIR)/lambda-inline-policies; \
	$(MAKE) -f $(ALRB_MAKEFILE) $(CACHE_DIR)/lambda-inline-policies;
	alr-helper report-step $@ done ok

.PHONY: update-policies
update-policies: update-managed-policies update-inline-policies ## re-attach all IAM policies (managed + custom inline)

########################################################################
# create/update Lambda function
########################################################################

$(CACHE_DIR)/image-digest: $(CACHE_DIR)/deploy | $(CACHE_DIR)
	$(NO_ECHO)alr-helper report-step $@ start; \
	chmod -f 644 $@ 2>/dev/null || true; \
	digest="$$(alr-helper --report-step $@ describe-images $(REPO_NAME) filter=imageDigest)"; \
	echo "$$digest" > $@ && chmod 444 $@ || { rm -f $@; exit 1; }; \
	alr-helper report-step $@ done ok;

$(CACHE_DIR)/lambda-function: \
    $(CACHE_DIR)/image-digest \
    $(CACHE_DIR)/ecr-repo \
    $(CACHE_DIR)/lambda-role \
    $(CACHE_DIR)/lambda-policies | $(CACHE_DIR)
	$(NO_ECHO)alr-helper report-step $@ start; \
	chmod -f 644 $@ 2>/dev/null || true; \
	DIGEST="$$(cat $(CACHE_DIR)/image-digest)"; \
	URI="$$(cat $(CACHE_DIR)/ecr-repo)"; \
	function="$$(alr-helper --report-step $@ get-function $(FUNCTION_NAME) 2>/dev/null)"; \
	if echo "$$function" | grep -q '"FunctionName"'; then \
	  response="$$(alr-helper --report-step $@ update-function $(FUNCTION_NAME) $$URI $$DIGEST $(VPC_WAIT_ARG))"; \
	elif [[ -z "$$function" ]]; then \
	  response="$$(alr-helper --report-step $@ create-function $(FUNCTION_NAME) $(ROLE_NAME) $$URI $(VPC_ARGS) $(VPC_WAIT_ARG))"; \
	else \
	  echo "ERROR: get-function failed: $$function" >&2; exit 1; \
	fi; \
	echo "$$URI@$$DIGEST" > $@ && chmod 444 $@ || { rm -f $@; exit 1; }; \
	alr-helper report-step $@ done ok;

MEMORY ?= 128

$(CACHE_DIR)/lambda-configuration: $(CACHE_DIR)/lambda-function $(CACHE_DIR)/log-group $(LAMBDA_ENV) $(wildcard lambda-handler.env) | $(CACHE_DIR)
	$(NO_ECHO)alr-helper report-step $@ start; \
	chmod -f 644 $@ 2>/dev/null || true; \
	alr-helper --report-step $@ update-function-configuration $(FUNCTION_NAME) \
	  memory-size:$(MEMORY) timeout:$(TIMEOUT) $(VPC_ARGS) $(VPC_WAIT_ARG) > $@ \
	  && chmod 444 $@ || { rm -f $@; exit 1; }; \
	alr-helper report-step $@ done ok

lambda-configuration: $(CACHE_DIR)/lambda-configuration ## update function configuration from $(LAMBDA_ENV)

.PHONY: update-lambda-configuration
update-lambda-configuration: ## force update of Lambda function configuration from $(LAMBDA_ENV)
	$(NO_ECHO)alr-helper report-step $@ start; \
	rm -f $(CACHE_DIR)/lambda-configuration || true; \
	$(MAKE) -f $(ALRB_MAKEFILE) lambda-configuration; \
	alr-helper report-step $@ done ok

.PHONY: lambda-pipeline
lambda-pipeline: ## provision full Lambda infrastructure for trigger type
ifneq ($(PLATFORM_IMAGE),)
ifneq ($(wildcard Dockerfile.platform),)
	$(MAKE) -f $(ALRB_MAKEFILE) platform
endif
endif
ifeq ($(TRIGGER_TYPE),eventbridge)
	$(MAKE) -f $(ALRB_MAKEFILE) lambda-eventbridge-pipeline
else ifneq ($(filter s3-sqs sqs,$(TRIGGER_TYPE)),)
	$(MAKE) -f $(ALRB_MAKEFILE) lambda-sqs-pipeline
else ifeq ($(TRIGGER_TYPE),s3-direct)
	$(MAKE) -f $(ALRB_MAKEFILE) lambda-s3-pipeline
else ifeq ($(TRIGGER_TYPE),ses-s3)
	$(MAKE) -f $(ALRB_MAKEFILE) lambda-ses-pipeline
else ifeq ($(TRIGGER_TYPE),sns)
	$(MAKE) -f $(ALRB_MAKEFILE) lambda-sns-pipeline
else ifeq ($(TRIGGER_TYPE),alb)
	$(MAKE) -f $(ALRB_MAKEFILE) lambda-alb-pipeline
else
	$(error Unknown or unset TRIGGER_TYPE: '$(TRIGGER_TYPE)'. \
	  Set TRIGGER_TYPE in lambda.env to one of: s3-sqs, sqs, eventbridge, s3-direct, ses-s3, sns, alb)
endif
ifneq ($(OVERLAY),)
	$(MAKE) -f $(ALRB_MAKEFILE) overlay
endif


.PHONY: docker-image-teardown
docker-image-teardown:
	$(NO_ECHO)alr-helper report-step $@ start; \
	alr-helper --report-step $@ delete-docker-image $(REPO_NAME):latest || true; \
	ecr_repo="$$(cat $(CACHE_DIR)/ecr-repo || true)"; \
	if [[ -n "$$ecr_repo" ]]; then \
	  alr-helper --report-step $@ delete-docker-image "$$ecr_repo:latest" || true; \
	fi

.PHONY: lambda-teardown
lambda-teardown: ## deprovision Lambda and all trigger-type infrastructure
	$(MAKE) -f $(ALRB_MAKEFILE) docker-image-teardown
ifeq ($(TRIGGER_TYPE),eventbridge)
	$(MAKE) -f $(ALRB_MAKEFILE) lambda-eventbridge-teardown
else ifneq ($(filter s3-sqs sqs,$(TRIGGER_TYPE)),)
	$(MAKE) -f $(ALRB_MAKEFILE) lambda-sqs-teardown
else ifeq ($(TRIGGER_TYPE),s3-direct)
	$(MAKE) -f $(ALRB_MAKEFILE) lambda-s3-teardown
else ifeq ($(TRIGGER_TYPE),ses-s3)
	$(MAKE) -f $(ALRB_MAKEFILE) lambda-ses-teardown
else ifeq ($(TRIGGER_TYPE),sns)
	$(MAKE) -f $(ALRB_MAKEFILE) lambda-sns-teardown
else ifeq ($(TRIGGER_TYPE),alb)
	$(MAKE) -f $(ALRB_MAKEFILE) lambda-alb-teardown
else
	$(error Unknown or unset TRIGGER_TYPE: '$(TRIGGER_TYPE)'. \
	  Set TRIGGER_TYPE in lambda.env to one of: s3-sqs, sqs, eventbridge, s3-direct, ses-s3, sns, alb)
endif
ifneq ($(OVERLAY),)
	$(MAKE) -f $(ALRB_MAKEFILE) overlay-teardown
endif
	$(MAKE) -f $(ALRB_MAKEFILE) log-group-teardown

########################################################################
# invoke Lambda function
########################################################################
invoke: $(CACHE_DIR)/lambda-function $(PAYLOAD) ## invoke Lambda function with test payload
	$(NO_ECHO)set -o pipefail; alr-helper invoke-function $(FUNCTION_NAME) $(PAYLOAD) | alr-helper report-output

########################################################################
# S3 lifecycle rule - must come before the pipelines that use it
########################################################################
include $(FRAMEWORK_DIR)/lifecycle.mk

########################################################################
# SNS
#   make TOPIC_NAME=my-topic FUNCTION_NAME=my-fn lambda-sns-pipeline
#   make lambda-sns-teardown
#   make sns   (test-invoke only)
########################################################################
include $(FRAMEWORK_DIR)/sns.mk

########################################################################
# SQS
#   make lambda-sqs-trigger QUEUE_NAME=lambda-runtime
########################################################################
include $(FRAMEWORK_DIR)/sqs.mk

########################################################################
# EventBridge
#   make lambda-eventbridge-trigger
#   make disable-eventbridge-rule
#   make enable-eventbridge-rule
#   make delete-eventbridge-rule
########################################################################
include $(FRAMEWORK_DIR)/eventbridge.mk

########################################################################
# S3
#   make lambda-s3-trigger BUCKET_NAME=some-bucket
#   aws s3 cp some-file s3://some-bucket/some-file
########################################################################
include $(FRAMEWORK_DIR)/s3.mk

########################################################################
# SES
#   make lambda-ses-pipeline BUCKET_NAME=some-bucket SES_RECIPIENTS=me@example.com
########################################################################
include $(FRAMEWORK_DIR)/ses.mk

include $(FRAMEWORK_DIR)/alb.mk

include $(FRAMEWORK_DIR)/log-group.mk

include $(FRAMEWORK_DIR)/overlay.mk

include $(FRAMEWORK_DIR)/base-image.mk

include $(FRAMEWORK_DIR)/platform.mk

include $(FRAMEWORK_DIR)/streaming.mk

CLEANFILES = \
    $(wildcard $(CACHE_DIR)/*.settings $(CACHE_DIR)/*.settings.previous $(CACHE_DIR)/*.value) \
    $(CACHE_DIR)/tarball-validated \
    $(CACHE_DIR)/deploy \
    $(CACHE_DIR)/ecr-repo \
    $(CACHE_DIR)/ecr-uri \
    $(CACHE_DIR)/ecr-lifecycle-policy \
    $(CACHE_DIR)/image \
    $(CACHE_DIR)/image-inputs \
    $(CACHE_DIR)/image-digest \
    $(CACHE_DIR)/lambda-function \
    $(CACHE_DIR)/lambda-function-url \
    $(CACHE_DIR)/lambda-function-url-permission \
    $(CACHE_DIR)/lambda-function-url-invoke-permission \
    $(CACHE_DIR)/lambda-policies \
    $(CACHE_DIR)/lambda-managed-policies \
    $(CACHE_DIR)/lambda-inline-policies \
    $(CACHE_DIR)/lambda-role \
    $(CACHE_DIR)/lambda-s3-permission \
    $(CACHE_DIR)/lambda-eventbridge-rule \
    $(CACHE_DIR)/lambda-eventbridge-permission \
    $(CACHE_DIR)/lambda-eventbridge-trigger \
    $(CACHE_DIR)/lambda-sqs-trigger \
    $(CACHE_DIR)/lambda-s3-trigger \
    $(CACHE_DIR)/lambda-configuration \
    $(CACHE_DIR)/lambda-sqs-response-types \
    $(CACHE_DIR)/policy-document \
    $(CACHE_DIR)/sns \
    $(CACHE_DIR)/sns-topic \
    $(CACHE_DIR)/lambda-sns-permission \
    $(CACHE_DIR)/lambda-sns-trigger \
    $(CACHE_DIR)/sqs-queue \
    $(CACHE_DIR)/s3-bucket \
    $(CACHE_DIR)/s3-lifecycle-rule \
    $(CACHE_DIR)/ses-rule-set \
    $(CACHE_DIR)/ses-bucket-policy \
    $(CACHE_DIR)/ses-receipt-rule \
    $(CACHE_DIR)/sqs-dlq \
    $(CACHE_DIR)/sqs-queue-policy \
    $(CACHE_DIR)/sqs-queue-redrive \
    $(CACHE_DIR)/lambda-sqs-permission \
    $(CACHE_DIR)/lambda-s3-sqs-trigger \
    $(CACHE_DIR)/lambda-concurrency \
    $(CACHE_DIR)/alb-lambda-permission \
    $(CACHE_DIR)/alb-target-group \
    $(CACHE_DIR)/alb-target-group-registration \
    $(CACHE_DIR)/alb-listener-rule \
    $(CACHE_DIR)/cpanfile \
    $(CACHE_DIR)/log-group \
    $(CACHE_DIR)/debian-packages \
    $(CACHE_DIR)/overlay \
    $(CACHE_DIR)/overlay-ecr-repo \
    $(CACHE_DIR)/platform \
    $(CACHE_DIR)/platform-ecr-repo

clean: ## forget what was built, but change nothing in AWS or Docker
	$(NO_ECHO)for a in $(CLEANFILES); do \
	  chmod 644 $$a 2>/dev/null || true; \
	done; \
	rm -f $(CLEANFILES)

.PHONY: \
    lambda-policies \
    lambda-function \
    lambda-eventbridge-trigger \
    lambda-role \
    ecr-repo \
    ecr-uri \
    ecr-lifecycle-policy \
    deploy \
    image \
    invoke \
    update-policies \
    update-managed-policies \
    update-inline-policies \
    lambda-s3-trigger \
    lambda-sqs-trigger \
    lambda-sns-trigger \
    sns

.PHONY: show-makefiles
show-makefiles:
	echo $(MAKEFILE_LIST)
