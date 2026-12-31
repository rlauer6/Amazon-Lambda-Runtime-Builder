#-*- mode: makefile; -*-

########################################################################
# SES Lambda Handler Infrastructure (ses-s3)
#
# SES receives mail and a receipt rule saves each message to a bucket.
# From there it is the s3-direct pipeline: see s3.mk.
#
#   mail -> SES receipt rule -> S3 bucket -> Lambda
########################################################################

SES_RECIPIENTS    ?=
RECEIPT_RULE_NAME ?= $(FUNCTION_NAME)
RULE_SET_NAME     ?= inbound-mail
CREATE_RULE_SET   ?= false

$(CACHE_DIR)/ses-rule-set: | $(CACHE_DIR) ## find (or create) the active SES receipt rule set
	$(NO_ECHO)alr-helper report-step $@ start; \
	rule_set="$$(alr-helper get-active-rule-set)" || exit 1; \
	if [[ -z "$$rule_set" ]]; then \
	  if [[ "$(CREATE_RULE_SET)" != "true" ]]; then \
	    echo "ERROR: there is no active SES receipt rule set in $(REGION). CREATE_RULE_SET=true to create one." >&2; \
	    alr-helper report-step $@ done fail; \
	    exit 1; \
	  fi; \
	  alr-helper --report-step $@ create-rule-set $(RULE_SET_NAME) || exit 1; \
	  rule_set="$(RULE_SET_NAME)"; \
	fi; \
	echo "$$rule_set" > $@ || { rm -f $@; exit 1; }; \
	chmod 444 $@; \
	alr-helper report-step $@ done ok

# SES checks that it can write to the bucket when the rule is created
$(CACHE_DIR)/ses-bucket-policy: \
    $(CACHE_DIR)/s3-bucket \
    $(CACHE_DIR)/ses-rule-set \
    $(LAMBDA_ENV) | $(CACHE_DIR) ## allow the receipt rule to write to the bucket
	$(NO_ECHO)alr-helper report-step $@ start; \
	chmod -f 644 $@ || true; \
	alr-helper --report-step $@ set-bucket-ses-policy \
	    $(BUCKET_NAME) \
	    $(RECEIPT_RULE_NAME) \
	    $(KEY_PREFIX) || { rm -f $@; exit 1; }; \
	alr-helper get-bucket-policy $(BUCKET_NAME) > $@ || { rm -f $@; exit 1; }; \
	chmod 444 $@; \
	alr-helper report-step $@ done ok

# The rule is last so that no mail arrives before the Lambda is ready.
$(CACHE_DIR)/ses-receipt-rule: \
    $(CACHE_DIR)/ses-bucket-policy \
    $(CACHE_DIR)/lambda-s3-trigger \
    $(LAMBDA_ENV) | $(CACHE_DIR) ## create or update the SES receipt rule
	$(NO_ECHO)alr-helper report-step $@ start; \
	chmod -f 644 $@ || true; \
	alr-helper --report-step $@ create-receipt-rule \
	    $(RECEIPT_RULE_NAME) \
	    $(BUCKET_NAME) \
	    "recipients:$(SES_RECIPIENTS)" \
	    $(if $(KEY_PREFIX),"prefix:$(KEY_PREFIX)") || { rm -f $@; exit 1; }; \
	alr-helper get-receipt-rule $(RECEIPT_RULE_NAME) > $@ || { rm -f $@; exit 1; }; \
	chmod 444 $@; \
	alr-helper report-step $@ done ok

.PHONY: lambda-ses-pipeline
lambda-ses-pipeline: \
    $(S3_LIFECYCLE) \
    $(CACHE_DIR)/ses-receipt-rule ## full ses-s3 infrastructure

# Delete the rule first, and stop if that fails. Otherwise SES would keep
# accepting mail that nothing processes. The rule set is never deleted.
.PHONY: lambda-ses-teardown
lambda-ses-teardown: ## deprovision full ses-s3 stack
	$(NO_ECHO)alr-helper report-step $@ start; \
	alr-helper --report-step $@ delete-receipt-rule $(RECEIPT_RULE_NAME) $(BUCKET_NAME) || exit 1; \
	alr-helper report-step $@ done ok
	$(MAKE) -f $(ALRB_MAKEFILE) lambda-s3-teardown
