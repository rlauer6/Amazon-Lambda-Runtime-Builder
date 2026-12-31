# Perl Lambda handler image
# Installs the handler distribution on top of perl-lambda-base.
#
# Layer 1: perl-lambda-base (runtime + all ALR deps)
# Layer 2: this image (handler distribution installed on top)
#
# Override PLATFORM_IMAGE to use a custom platform layer between
# perl-lambda-base and the handler e.g.:
#   docker build --build-arg PLATFORM_IMAGE=my-platform:latest ...

ARG PLATFORM_IMAGE=perl-lambda-base:latest
ARG BUILDER_IMAGE=debian:trixie-slim

########################################################################
FROM ${BUILDER_IMAGE} AS builder
########################################################################

# cpm looks here first, then on CPAN
ARG RESOLVER=""
ARG EXTRA_BUILD_PACKAGES=""
ARG DIST_TARBALL=""

RUN apt-get update && \
    apt-get install -y --no-install-recommends \
        perl libssl3 libexpat1 zlib1g ca-certificates \
        gcc make libssl-dev libexpat-dev zlib1g-dev libperl-dev curl \
        ${EXTRA_BUILD_PACKAGES} && \
    curl -fsSL https://raw.githubusercontent.com/skaji/cpm/main/cpm | perl - install -g App::cpm && \
    apt-get clean && \
    rm -rf /var/lib/apt/lists/*

WORKDIR /usr/src/app
RUN mkdir -p /usr/src/app/local

COPY cpanfile /usr/src/app

# Only downloads are cached. If installed modules were, the image would have
# old versions, and modules that other functions use. cpm runs a
# distribution's postamble only if it has --use-install-command.
RUN --mount=type=cache,target=/root/.perl-cpm/cache \
  cpm install --show-build-log-on-failure --use-install-command \
    -L /usr/src/app/local ${RESOLVER:+--resolver "${RESOLVER}"}

COPY ${DIST_TARBALL} /usr/src/app/
RUN cpm install --show-build-log-on-failure --use-install-command \
    -L /usr/src/app/local ${RESOLVER:+--resolver "${RESOLVER}"} ${DIST_TARBALL}

########################################################################
# Reinstall any modules that may also be in development
########################################################################
ARG CACHE_BUST=0
RUN echo ${CACHE_BUST}

COPY requires.reinstall* /tmp/
RUN if [ -f /tmp/requires.reinstall ]; then \
      cpm install --reinstall ${RESOLVER:+--resolver "${RESOLVER}"} \
        -L /usr/src/app/local \
        --show-build-log-on-failure --use-install-command \
        --verbose --no-prebuilt \
        $(cat /tmp/requires.reinstall | tr '\n' ' '); \
    fi

########################################################################
# Runtime stage — built on perl-lambda-base which already contains the
# Perl runtime, bootstrap, plambda.pl, and all ALR dependencies.
# Only the handler distribution's installed modules are added here.
########################################################################
FROM ${PLATFORM_IMAGE}
########################################################################

ARG HANDLER_CLASS="LambdaHandler"
ARG EXTRA_RUNTIME_PACKAGES=""

WORKDIR /usr/src/app

# Handler-specific runtime shared libraries (no-op when unset)
RUN if [ -n "${EXTRA_RUNTIME_PACKAGES}" ]; then \
      apt-get update --fix-missing && \
      apt-get install -y --no-install-recommends ${EXTRA_RUNTIME_PACKAGES} && \
      apt-get clean && \
      rm -rf /var/lib/apt/lists/*; \
    fi

# Add only the handler distribution — everything else is in the base image
COPY --from=builder /usr/src/app/local /usr/src/app/local

ENV LAMBDA_MODULE=${HANDLER_CLASS}

ENTRYPOINT ["/usr/local/bin/bootstrap"]
