#-*- mode: makefile; -*-

########################################################################
# SQS Lambda Handler Infrastructure
#
# Full indexer setup:
#   make QUEUE_NAME=orepan2-indexer \
#        BUCKET_NAME=cpan.openbedrock.net \
#        KEY_PREFIX=authors/id/ \
#        FUNCTION_NAME=orepan2-indexer \
#        lambda-sqs-indexer
#
# Test queue only:
#   make QUEUE_NAME=fu-man-queue lambda-sqs-trigger
#
########################################################################

QUEUE_NAME         ?= lambda-runtime
DLQ_NAME           ?= $(QUEUE_NAME)-dlq
DLQ_RETENTION      ?= 1209600
BATCH_SIZE         ?= 1
RETENTION          ?= 86400
VISIBILITY_TIMEOUT ?= 360
RECEIVE_COUNT      ?= 3
S3_EVENT           ?= s3:ObjectCreated:*
CONCURRENCY        ?= 1

# You may use a queue that you already had. It is changed only if a setting
# of yours changed since the last build, and not the name. Otherwise
# compare-queue-attributes says what is different.
SQS_CHANGED = [[ -e $@.settings.previous && "$$(cut -d' ' -f1 $@.settings.previous)" = "$(firstword $(SETTINGS))" ]]

$(CACHE_DIR)/sqs-queue-redrive $(CACHE_DIR)/sqs-queue-redrive.settings: SETTINGS = $(QUEUE_NAME) $(DLQ_NAME) $(RECEIVE_COUNT)
$(CACHE_DIR)/sqs-dlq $(CACHE_DIR)/sqs-dlq.settings: SETTINGS = $(DLQ_NAME) $(DLQ_RETENTION)
$(CACHE_DIR)/sqs-queue $(CACHE_DIR)/sqs-queue.settings: SETTINGS = $(QUEUE_NAME) $(RETENTION) $(VISIBILITY_TIMEOUT)
$(CACHE_DIR)/sqs-queue-policy.settings: SETTINGS = $(QUEUE_NAME) $(BUCKET_NAME)
$(CACHE_DIR)/lambda-concurrency.settings: SETTINGS = $(CONCURRENCY)
$(CACHE_DIR)/lambda-sqs-trigger.settings: SETTINGS = $(QUEUE_NAME) $(BATCH_SIZE)
$(CACHE_DIR)/lambda-s3-sqs-trigger.settings: SETTINGS = $(NOTIFICATION_ID) $(BUCKET_NAME) $(QUEUE_NAME) $(S3_EVENT) $(KEY_PREFIX)

$(CACHE_DIR)/sqs-queue-redrive: $(CACHE_DIR)/sqs-queue-redrive.settings $(CACHE_DIR)/sqs-queue $(CACHE_DIR)/sqs-dlq | $(CACHE_DIR) ## ensure redrive policy is set on queue
	$(NO_ECHO)alr-helper report-step $@ start; \
	rm -f $@; \
	policy="$$(alr-helper --report-step $@ get-queue-attributes $(QUEUE_NAME) RedrivePolicy | dnk get Attributes.RedrivePolicy)"; \
	if [[ -z "$$policy" ]] || $(SQS_CHANGED); then \
	    alr-helper --report-step $@ set-queue-redrive-policy \
	        $(QUEUE_NAME) \
	        $(DLQ_NAME) \
	        $(RECEIVE_COUNT) || exit 1; \
	else \
	    alr-helper compare-queue-attributes $(QUEUE_NAME) receive_count:$(RECEIVE_COUNT) | alr-helper report-output; \
	fi; \
	alr-helper --report-step $@ get-queue-attributes $(QUEUE_NAME) RedrivePolicy > $@ || { rm -f $@; exit 1; }; \
	rm -f $@.settings.previous; \
	chmod 444 $@ || true
	alr-helper report-step $@ done ok

$(CACHE_DIR)/sqs-dlq: $(CACHE_DIR)/sqs-dlq.settings | $(CACHE_DIR) ## create dead letter queue
	$(NO_ECHO)alr-helper report-step $@ start; \
	rm -f $@; \
	queues="$$(alr-helper --report-step $@ list-queues)" || exit 1; \
	if ! printf '%s\n' "$$queues" | grep -qF '/$(DLQ_NAME)"'; then \
	    alr-helper --report-step $@ create-queue $(DLQ_NAME) \
	        retention:$(DLQ_RETENTION) || exit 1; \
	elif $(SQS_CHANGED); then \
	    alr-helper --report-step $@ set-queue-attributes $(DLQ_NAME) \
	        retention:$(DLQ_RETENTION) || exit 1; \
	else \
	    alr-helper compare-queue-attributes $(DLQ_NAME) \
	        retention:$(DLQ_RETENTION) | alr-helper report-output; \
	fi; \
	alr-helper --report-step $@ get-queue-attributes $(DLQ_NAME) > $@ || { rm -f $@; exit 1; }; \
	rm -f $@.settings.previous; \
	chmod 444 $@ || true; \
	alr-helper report-step $@ done ok

$(CACHE_DIR)/sqs-queue: $(CACHE_DIR)/sqs-queue.settings $(CACHE_DIR)/sqs-dlq | $(CACHE_DIR) ## create SQS queue with visibility timeout and redrive policy
	$(NO_ECHO)alr-helper report-step $@ start; \
	rm -f $@; \
	queues="$$(alr-helper --report-step $@ list-queues)" || exit 1; \
	if ! printf '%s\n' "$$queues" | grep -qF '/$(QUEUE_NAME)"'; then \
	    alr-helper --report-step $@ create-queue $(QUEUE_NAME) \
	        retention:$(RETENTION) \
	        timeout:$(VISIBILITY_TIMEOUT) \
	        receive_count:$(RECEIVE_COUNT) \
	        dlq:$(DLQ_NAME) || { rm -f $@ && exit 1; }; \
	elif $(SQS_CHANGED); then \
	    alr-helper --report-step $@ set-queue-attributes $(QUEUE_NAME) \
	        retention:$(RETENTION) \
	        timeout:$(VISIBILITY_TIMEOUT) || exit 1; \
	else \
	    alr-helper compare-queue-attributes $(QUEUE_NAME) \
	        retention:$(RETENTION) \
	        timeout:$(VISIBILITY_TIMEOUT) | alr-helper report-output; \
	fi; \
	alr-helper --report-step $@ get-queue-attributes $(QUEUE_NAME) > $@ || { rm -f $@; exit 1; }; \
	rm -f $@.settings.previous; \
	chmod 444 $@

$(CACHE_DIR)/sqs-queue-policy: $(CACHE_DIR)/sqs-queue-policy.settings $(CACHE_DIR)/sqs-queue | $(CACHE_DIR) ## grant S3 permission to send messages to the queue
	$(NO_ECHO)chmod -f 644 $@ || true; \
	alr-helper report-step $@ start; \
	alr-helper --report-step $@ set-queue-bucket-policy \
	    $(QUEUE_NAME) \
	    $(BUCKET_NAME) || { rm -f $@; exit 1; };\
	alr-helper --report-step $@ get-queue-attributes $(QUEUE_NAME) Policy > $@ || { rm -f $@; exit 1; }; \
	chmod 444 $@
	alr-helper report-step $@ done ok

$(CACHE_DIR)/lambda-concurrency: $(CACHE_DIR)/lambda-concurrency.settings $(CACHE_DIR)/lambda-function | $(CACHE_DIR) ## set Lambda reserved concurrency to 1 for serial indexing
	$(NO_ECHO)alr-helper report-step $@ start; \
	chmod -f 644 $@ || true; \
	alr-helper --report-step $@ put-function-concurrency $(FUNCTION_NAME) $(CONCURRENCY) > $@ || { rm -f $@ && exit 1; }; \
	chmod 444 $@
	alr-helper report-step $@ done ok

$(CACHE_DIR)/lambda-sqs-trigger: \
    $(CACHE_DIR)/lambda-sqs-trigger.settings \
    $(CACHE_DIR)/lambda-function \
    $(CACHE_DIR)/sqs-queue \
    $(CACHE_DIR)/sqs-queue-redrive | $(CACHE_DIR)
ifneq ($(TRIGGER_TYPE),sqs)
$(CACHE_DIR)/lambda-sqs-trigger: $(CACHE_DIR)/lambda-sqs-permission
endif

$(CACHE_DIR)/lambda-sqs-trigger:
	$(NO_ECHO)alr-helper report-step $@ start; \
	chmod -f 644 $@ || true; \
	mappings="$$(alr-helper --report-step $@ list-eventsource-mappings \
	    $(FUNCTION_NAME) \
	    queue:$(QUEUE_NAME))"; \
	uuid="$$(echo "$$mappings" | dnk 'EventSourceMappings[0].UUID')"; \
	if [[ -z "$$uuid" || "$$uuid" = "None" ]]; then \
	    trigger="$$(alr-helper --report-step $@ create-eventsource-mappings \
	        $(FUNCTION_NAME) \
	        queue:$(QUEUE_NAME) \
	        batch-size:$(BATCH_SIZE))" \
	        || { rm -f $@; exit 1; }; \
	    uuid="$$(echo "$$trigger" | dnk UUID)"; \
	    test -n "$$uuid" || { rm -f $@; exit 1; }; \
	    alr-helper --report-step $@ wait-eventsource-mapping-enabled $$uuid \
	        || { rm -f $@; exit 1; }; \
	elif [[ "$$(echo "$$mappings" | dnk 'EventSourceMappings[0].BatchSize')" != "$(BATCH_SIZE)" ]]; then \
	    alr-helper --report-step $@ update-eventsource-mapping uuid:$$uuid batch-size:$(BATCH_SIZE) \
	        || { rm -f $@; exit 1; }; \
	    alr-helper --report-step $@ wait-eventsource-mapping-enabled $$uuid \
	        || { rm -f $@; exit 1; }; \
	fi; \
	alr-helper --report-step $@ list-eventsource-mappings \
	    $(FUNCTION_NAME) \
	    queue:$(QUEUE_NAME) \
	    filter='EventSourceMappings[0]' > $@ \
	    || { rm -f $@; exit 1; }; \
	chmod 444 $@; \
	alr-helper report-step $@ done ok

$(CACHE_DIR)/lambda-s3-sqs-trigger: \
    $(CACHE_DIR)/lambda-s3-sqs-trigger.settings \
    $(CACHE_DIR)/sqs-queue-policy \
    $(CACHE_DIR)/s3-bucket | $(CACHE_DIR) ## update S3 bucket notification to deliver to SQS
	$(NO_ECHO)chmod -f 644 $@ || true; \
	alr-helper report-step $@ start; \
	alr-helper --report-step $@ put-bucket-notification \
	    $(BUCKET_NAME) \
	    id:$(NOTIFICATION_ID) \
	    sqs:$(QUEUE_NAME) \
	    "event:$(S3_EVENT)" \
	    "name:prefix,value:$(KEY_PREFIX)" || { rm -f $@ && exit 1; }; \
	alr-helper get-bucket-notification $(BUCKET_NAME) > $@ || { rm -f $@ && exit 1; }; \
	chmod 444 $@; \
	alr-helper report-step $@ done ok

ifneq ($(TRIGGER_TYPE),sqs)
SQS_BUCKET_TRIGGER := $(S3_LIFECYCLE) $(CACHE_DIR)/lambda-s3-sqs-trigger
endif

.PHONY: lambda-sqs-pipeline
lambda-sqs-pipeline: \
    $(CACHE_DIR)/lambda-sqs-trigger \
    $(CACHE_DIR)/lambda-concurrency \
    $(CACHE_DIR)/lambda-configuration \
    $(SQS_BUCKET_TRIGGER) \
    $(CACHE_DIR)/lambda-sqs-response-types

$(CACHE_DIR)/lambda-sqs-permission: \
    $(CACHE_DIR)/lambda-function \
    $(CACHE_DIR)/sqs-queue | $(CACHE_DIR)
	$(NO_ECHO)alr-helper report-step $@ start; \
	chmod -f 644 $@ 2>/dev/null || true; \
	permission="$$(alr-helper --report-step $@ get-lambda-policy $(FUNCTION_NAME) 2>&1 || true)"; \
	if ! echo "$$permission" | grep -qF 'arn:aws:sqs:$(REGION):$(AWS_ACCOUNT):$(QUEUE_NAME)\"'; then \
	    alr-helper --report-step $@ add-permission \
	        $(FUNCTION_NAME) \
	        sqs-trigger-$(QUEUE_NAME) \
	        lambda:InvokeFunction \
	        sqs.amazonaws.com \
	        arn:aws:sqs:$(REGION):$(AWS_ACCOUNT):$(QUEUE_NAME) \
	        || { rm -f $@; exit 1; }; \
	fi; \
	alr-helper --report-step $@ get-lambda-policy $(FUNCTION_NAME) > $@ \
	    || { rm -f $@; exit 1; }; \
	chmod 444 $@; \
	alr-helper report-step $@ done ok

PARTIAL_BATCH_RESPONSE ?= false

ifeq ($(PARTIAL_BATCH_RESPONSE),true)
  RESPONSE_TYPES_ARG = response-types:@ReportBatchItemFailures
else
  RESPONSE_TYPES_ARG = response-types:@
endif

$(CACHE_DIR)/lambda-sqs-response-types: $(CACHE_DIR)/lambda-sqs-trigger lambda.env | $(CACHE_DIR)
	$(NO_ECHO)alr-helper report-step $@ start; \
	chmod -f 644 $@ 2>/dev/null || true; \
	uuid="$$(alr-helper --report-step $@ list-eventsource-mappings $(FUNCTION_NAME) queue:$(QUEUE_NAME) | dnk 'EventSourceMappings[0].UUID')"; \
	alr-helper --report-step $@ wait-eventsource-mapping-enabled $$uuid; \
	rsp="$$(alr-helper --report-step $@ update-eventsource-mapping uuid:$$uuid $(RESPONSE_TYPES_ARG))"; \
	test -n "$$rsp" || { rm -f $@ && exit 1; }; \
	echo "$$rsp" > $@ || { rm -f $@ && exit 1; }; \
	chmod 444 $@
	alr-helper report-step $@ done ok

.PHONY: lambda-sqs-teardown
lambda-sqs-teardown: _lambda-sqs-teardown clean ## deprovision SQS stack (and S3 notification for s3-sqs)

.PHONY: _lambda-sqs-teardown
_lambda-sqs-teardown:
	$(NO_ECHO)alr-helper report-step $@ start;
ifneq ($(TRIGGER_TYPE),sqs)
	$(NO_ECHO)alr-helper --report-step $@ remove-bucket-notification $(BUCKET_NAME) $(NOTIFICATION_ID) sqs:$(QUEUE_NAME) || true
endif
	$(NO_ECHO)uuid="$$(alr-helper --report-step $@ list-eventsource-mappings $(FUNCTION_NAME) queue:$(QUEUE_NAME) | dnk 'EventSourceMappings[0].UUID')"; \
	if [[ -n "$$uuid" ]]; then \
	  alr-helper --report-step $@ delete-eventsource-mappings $$uuid || true; \
	fi; \
	alr-helper --report-step $@ delete-queue $(QUEUE_NAME) || true; \
	alr-helper --report-step $@ delete-queue $(DLQ_NAME) || true; \
	alr-helper --report-step $@ delete-function $(FUNCTION_NAME) || true; \
	alr-helper --report-step $@ detach-all-policies $(ROLE_NAME) || true; \
	alr-helper --report-step $@ delete-role $(ROLE_NAME) || true; \
	alr-helper --report-step $@ delete-repo $(REPO_NAME) || true
	alr-helper report-step $@ done ok
