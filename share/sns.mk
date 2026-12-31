#-*- mode: makefile; -*-

########################################################################
# SNS Lambda Handler Infrastructure
#
# Full pipeline:
#   make TOPIC_NAME=orepan2-events \
#        FUNCTION_NAME=orepan2-s3-handler \
#        lambda-sns-pipeline
#
# Test invoke only:
#   make PAYLOAD=payload-sns.json sns
########################################################################

TOPIC_NAME ?= lambda-runtime

$(CACHE_DIR)/sns-topic.settings: SETTINGS = $(TOPIC_NAME)

$(CACHE_DIR)/sns-topic: $(CACHE_DIR)/sns-topic.settings | $(CACHE_DIR) ## create SNS topic (CreateTopic is naturally idempotent)
	$(NO_ECHO)alr-helper report-step $@ start; \
	rm -f $@; \
	topic_arn="$$(alr-helper --report-step $@ create-topic $(TOPIC_NAME) | dnk TopicArn)"; \
	test -z "$$topic_arn" && { rm -f $@ && exit 1; }; \
	echo "$$topic_arn" > $@ || { rm -f $@ && exit 1; }; \
	chmod 444 $@
	alr-helper report-step $@ done ok

# Each topic needs its own permission. The policy is JSON in a JSON string,
# so there is a \" after the ARN.
$(CACHE_DIR)/lambda-sns-permission: $(CACHE_DIR)/lambda-function $(CACHE_DIR)/sns-topic | $(CACHE_DIR) ## grant SNS permission to invoke Lambda
	$(NO_ECHO)alr-helper report-step $@ start; \
	topic_arn="$$(cat $(CACHE_DIR)/sns-topic)"; \
	permission="$$(alr-helper --report-step $@ get-lambda-policy $(FUNCTION_NAME) 2>&1 || true)"; \
	if ! echo "$$permission" | grep -qF "$$topic_arn\\\""; then \
	    alr-helper --report-step $@ add-permission \
	        $(FUNCTION_NAME) \
	        sns-trigger-$(TOPIC_NAME) \
	        lambda:InvokeFunction \
	        sns.amazonaws.com \
	        $$topic_arn || { rm -f $@ && exit 1; }; \
	fi; \
	rm -f $@; \
	echo "$(TOPIC_NAME)" > $@ || { rm -f $@ && exit 1; }; \
	chmod 444 $@
	alr-helper report-step $@ done ok

# Lambda-protocol same-account SNS subscriptions are auto-confirmed by AWS.
# Confirmation is only required for http/https/email endpoints or
# cross-account subscriptions (see AWS Subscribe API docs), so there is no
# step that waits for it. ReturnSubscriptionArn is set to true in
# cmd_sns_subscribe regardless, so the real ARN comes back rather than the
# literal string "pending confirmation" even in edge cases.
$(CACHE_DIR)/lambda-sns-trigger: \
    $(CACHE_DIR)/lambda-function \
    $(CACHE_DIR)/sns-topic \
    $(CACHE_DIR)/lambda-sns-permission | $(CACHE_DIR) ## subscribe Lambda function to SNS topic
	$(NO_ECHO)alr-helper report-step $@ start; \
	rm -f $@; \
	topic_arn="$$(cat $(CACHE_DIR)/sns-topic)"; \
	test -n "$$topic_arn" || { echo "ERROR: could not determine the ARN of $(TOPIC_NAME)" >&2; exit 1; }; \
	lambda_arn="$$(alr-helper --report-step $@ get-function-arn $(FUNCTION_NAME))"; \
	test -n "$$lambda_arn" || { echo "ERROR: could not determine the ARN of $(FUNCTION_NAME)" >&2; exit 1; }; \
	rsp="$$(alr-helper --report-step $@ get-subscription $$topic_arn $$lambda_arn)"; \
	if [[ -z "$$rsp" ]]; then \
	  rsp="$$(alr-helper --report-step $@ subscribe \
	    $$topic_arn \
	    protocol:lambda \
	    endpoint=$$lambda_arn)"; \
	fi; \
	test -n "$$rsp" || { echo "ERROR: could not subscribe $(FUNCTION_NAME) to $(TOPIC_NAME)" >&2; exit 1; }; \
	echo "$$rsp" > $@ || { rm -f $@; exit 1; }; \
	chmod 444 $@; \
	alr-helper report-step $@ done ok

.PHONY: lambda-sns-pipeline
lambda-sns-pipeline: \
    $(CACHE_DIR)/lambda-sns-trigger \
    $(CACHE_DIR)/lambda-configuration ## full SNS infrastructure: topic, permission, subscription

.PHONY: lambda-sns-teardown
lambda-sns-teardown: _lambda-sns-teardown clean ## deprovision full SNS stack

# NOTE: topic deletion is NOT included in _lambda-sns-teardown by default.
# Topics may be shared across multiple subscribers (unlike a single
# Lambda's queue), so deleting it here could break other consumers.
# Unsubscribe is always safe and always performed. Uncomment the
# delete-topic line below only if you know this topic is exclusive to
# this Lambda.
.PHONY: _lambda-sns-teardown
_lambda-sns-teardown:
	$(NO_ECHO)alr-helper report-step $@ start; \
	topic="$$(cat $(CACHE_DIR)/sns-topic 2>/dev/null || true)"; \
	if subscription="$$(alr-helper --report-step $@ get-subscription $${topic:-$(TOPIC_NAME)} \
	    arn:aws:lambda:$(REGION):$(AWS_ACCOUNT):function:$(FUNCTION_NAME))" && [[ -n "$$subscription" ]]; then \
	  alr-helper --report-step $@ unsubscribe "$$(echo "$$subscription" | dnk SubscriptionArn)" || true; \
	fi; \
	alr-helper --report-step $@ delete-function $(FUNCTION_NAME) || true; \
	alr-helper --report-step $@ detach-all-policies $(ROLE_NAME) || true; \
	alr-helper --report-step $@ delete-role $(ROLE_NAME) || true; \
	alr-helper --report-step $@ delete-repo $(REPO_NAME) || true; \
	alr-helper report-step $@ done ok

########################################################################
# SNS Lambda Handler test
#
# make PAYLOAD=payload-sns.json sns
#
########################################################################

$(CACHE_DIR)/sns: $(CACHE_DIR)/lambda-function $(PAYLOAD) | $(CACHE_DIR) ## invoke Lambda with SNS test payload
	$(NO_ECHO)alr-helper invoke-function $(FUNCTION_NAME) $(PAYLOAD) | tee $@
