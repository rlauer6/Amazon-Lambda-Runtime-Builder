#-*- mode: makefile; -*-

########################################################################
# S3 lifecycle rule
#
# Deletes files from the trigger's bucket after EXPIRE_DAYS. The rule
# covers only KEY_PREFIX, or the whole bucket if there is no prefix, and
# never changes the bucket's other rules.
#
# Included before the pipelines that use S3_LIFECYCLE.
########################################################################

EXPIRE_DAYS ?=

ifneq ($(strip $(EXPIRE_DAYS)),)
S3_LIFECYCLE = $(CACHE_DIR)/s3-lifecycle-rule
else ifneq ($(wildcard $(CACHE_DIR)/s3-lifecycle-rule),)
# expire_days was removed, so remove the rule that we added for it
S3_LIFECYCLE = remove-s3-lifecycle-rule
endif

$(CACHE_DIR)/s3-lifecycle-rule: \
    $(CACHE_DIR)/s3-bucket \
    $(LAMBDA_ENV) | $(CACHE_DIR) ## delete files from the bucket after EXPIRE_DAYS
	$(NO_ECHO)alr-helper report-step $@ start; \
	chmod -f 644 $@ || true; \
	alr-helper --report-step $@ put-lifecycle-rule \
	    $(BUCKET_NAME) \
	    $(FUNCTION_NAME) \
	    "days:$(EXPIRE_DAYS)" \
	    "prefix:$(KEY_PREFIX)" || { rm -f $@; exit 1; }; \
	alr-helper get-lifecycle-rule $(BUCKET_NAME) $(FUNCTION_NAME) > $@ || { rm -f $@; exit 1; }; \
	chmod 444 $@; \
	alr-helper report-step $@ done ok

.PHONY: remove-s3-lifecycle-rule
remove-s3-lifecycle-rule: $(CACHE_DIR)/s3-bucket
	$(NO_ECHO)alr-helper report-step $@ start; \
	alr-helper --report-step $@ delete-lifecycle-rule $(BUCKET_NAME) $(FUNCTION_NAME) || exit 1; \
	rm -f $(CACHE_DIR)/s3-lifecycle-rule; \
	alr-helper report-step $@ done ok
