#-*- mode: makefile; -*-

# Anyone who has the URL can use the function. Each permission has a
# condition: without invoked-via-function-url any AWS account could also
# invoke the function directly.

INVOKE_MODE ?= RESPONSE_STREAM

$(CACHE_DIR)/lambda-function-url:  $(CACHE_DIR)/lambda-function-url-permission \
    $(CACHE_DIR)/lambda-function-url-invoke-permission | $(CACHE_DIR) ## create Lambda function URL for streaming
	$(NO_ECHO)alr-helper report-step $@ start; \
	chmod -f 644 $@ 2>/dev/null || true; \
	rm -f $@; \
	err=$$(mktemp); trap 'rm -f $$err' EXIT; \
	if rsp="$$(alr-helper get-function-url-config $(FUNCTION_NAME) 2>$$err)"; then \
	    :; \
	elif grep -q 'ERROR(404)' $$err; then \
	    rsp="$$(alr-helper --report-step $@ create-function-url-config $(FUNCTION_NAME) $(INVOKE_MODE))" || exit 1; \
	else \
	    cat $$err >&2; \
	    exit 1; \
	fi; \
	url="$$(echo "$$rsp" | dnk FunctionUrl)"; \
	test -n "$$url" || { echo "ERROR: could not determine the Function URL of $(FUNCTION_NAME)" >&2; exit 1; }; \
	echo "$$url" > $@ && chmod 444 $@; \
	echo "Function URL: $$url" | alr-helper report-output; \
	alr-helper report-step $@ done ok

$(CACHE_DIR)/lambda-function-url-permission: $(CACHE_DIR)/lambda-function | $(CACHE_DIR)
	$(NO_ECHO)alr-helper report-step $@ start; \
	permission="$$(alr-helper --report-step $@ get-lambda-policy $(FUNCTION_NAME) 2>&1 || true)"; \
	if echo "$$permission" | grep -q 'ResourceNotFoundException' || \
	   ! echo "$$permission" | grep -q 'InvokeFunctionUrl'; then \
	    permission="$$(alr-helper --report-step $@ add-permission \
	        $(FUNCTION_NAME) \
	        allow-public-url \
	        lambda:InvokeFunctionUrl \
	        '*' \
	        function-url-auth-type:NONE)"; \
	fi; \
	test -e $@ || echo "$$permission" > $@
	alr-helper report-step $@ done ok

$(CACHE_DIR)/lambda-function-url-invoke-permission: $(CACHE_DIR)/lambda-function | $(CACHE_DIR)
	$(NO_ECHO)alr-helper report-step $@ start; \
	permission="$$(alr-helper --report-step $@ get-lambda-policy $(FUNCTION_NAME) 2>&1 || true)"; \
	if echo "$$permission" | grep -q 'ResourceNotFoundException' || \
	   ! echo "$$permission" | grep -q 'allow-public-url-invoke'; then \
	    permission="$$(alr-helper --report-step $@ add-permission \
	        $(FUNCTION_NAME) \
	        allow-public-url-invoke \
	        lambda:InvokeFunction \
	        '*' \
	        invoked-via-function-url:true)"; \
	fi; \
	test -e $@ || echo "$$permission" > $@
	alr-helper report-step $@ done ok

.PHONY: lambda-function-url-teardown
lambda-function-url-teardown: ## delete the function URL and its permissions, but not the function
	$(NO_ECHO)alr-helper report-step $@ start; \
	remove() { \
	    rsp="$$(alr-helper --report-step $@ "$$@" 2>&1)" && return 0; \
	    echo "$$rsp" | grep -q 'ERROR(404)' && return 0; \
	    echo "$$rsp" >&2; \
	    return 1; \
	}; \
	remove delete-function-url-config $(FUNCTION_NAME) || exit 1; \
	remove remove-permission $(FUNCTION_NAME) allow-public-url || exit 1; \
	remove remove-permission $(FUNCTION_NAME) allow-public-url-invoke || exit 1; \
	rm -f $(CACHE_DIR)/lambda-function-url \
	      $(CACHE_DIR)/lambda-function-url-permission \
	      $(CACHE_DIR)/lambda-function-url-invoke-permission; \
	alr-helper report-step $@ done ok

.PHONY: test-streaming
test-streaming:  $(CACHE_DIR)/lambda-function-url ## invoke Lambda function URL with curl
	$(NO_ECHO)set -o pipefail; curl -sN $$(cat $(CACHE_DIR)/lambda-function-url) | alr-helper report-output
