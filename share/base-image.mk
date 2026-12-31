#-*- mode: makefile; -*-

########################################################################
# The image that has Perl and Amazon::Lambda::Runtime. All of your
# functions share it. A build creates it if it is not on this machine.
#
# The Dockerfile comes with Amazon::Lambda::Runtime. To change it, copy it
# and set BASE_DOCKERFILE.
########################################################################

BASE_DOCKERFILE ?=

# $(1) - options for docker build
define build_base_image
alr-helper report-step base-image start; \
dockerfile="$(strip $(BASE_DOCKERFILE))"; \
if [[ -z "$$dockerfile" ]]; then \
  dockerfile="$$(perl -MFile::ShareDir=dist_file -e 'print dist_file(q{Amazon-Lambda-Runtime}, q{Dockerfile})' 2>/dev/null || true)"; \
fi; \
if [[ ! -f "$$dockerfile" ]]; then \
  alr-helper report-step base-image done fail; \
  if [[ -n "$$dockerfile" ]]; then \
    echo "ERROR: $$dockerfile not found - check BASE_DOCKERFILE" >&2; \
  else \
    echo "ERROR: no Dockerfile for $(BASE_IMAGE) - install Amazon::Lambda::Runtime 2.3.0 or later" >&2; \
  fi; \
  exit 1; \
fi; \
version="$$(perl -MAmazon::Lambda::Runtime -e 'print Amazon::Lambda::Runtime->VERSION' 2>/dev/null || true)"; \
alr-helper report-step base-image docker-build start; \
docker build $(1) \
  --build-arg ALR_VERSION="$${version:-0}" \
  --build-arg RESOLVER="$(RESOLVER)" \
  -t $(BASE_IMAGE) - < "$$dockerfile" 2>&1 || { \
    alr-helper report-step base-image docker-build fail; \
    exit 1; \
  }; \
alr-helper report-step base-image docker-build ok; \
alr-helper report-step base-image done ok
endef

.PHONY: base-image
base-image: ## rebuild perl-lambda-base, for a new version of the runtime or of Debian's packages
	$(NO_ECHO)$(call build_base_image,--no-cache --pull)

.PHONY: base-image-exists
base-image-exists:
	$(NO_ECHO)docker image inspect $(BASE_IMAGE) >/dev/null 2>&1 && exit 0; \
	$(build_base_image)
