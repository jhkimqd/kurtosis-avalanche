# The tools service: existing command-line tools, no code of this package.
#
#   avalanchego    generates node identities (static_files/scripts/network.sh)
#   platform-cli   signs and sends P-Chain transactions
#   cast           signs and sends EVM transactions, ABI encoding
#   curl, jq       JSON-RPC calls and JSON files
#
# The setup scripts that call them live in static_files/scripts and are
# mounted at run time, so a change to a script needs no rebuild.
#
# Debian 13 (trixie-20261123): the platform-cli release needs glibc 2.38 or later.
FROM debian@sha256:3cda3ca472ce45507a5109c6a3907093e24d9ae67d55954c9a07a45665dafba2

# The AvalancheGo binary of the node image, at the same digest as
# IMAGES["avalanchego"] in src/config/constants.star (a test compares them).
COPY --from=avaplatform/avalanchego@sha256:074601e111d19237e3f58207576b70058e8aebfa394dc7fde2a1348c461ecf12 \
    /avalanchego/build/avalanchego /avalanchego/build/avalanchego

# curl and jq come from the Debian snapshot that the base image names in its
# sources, so a rebuild installs the same versions.
RUN sed -i -E '/^# http:\/\/snapshot\.debian\.org/{s/^# /URIs: /;n;d}' /etc/apt/sources.list.d/debian.sources && \
    apt-get -o Acquire::Check-Valid-Until=false update && \
    apt-get install -y --no-install-recommends ca-certificates curl jq && \
    rm -rf /var/lib/apt/lists/*

# Release archives, pinned by version and SHA-256 for each architecture.
ARG PLATFORM_CLI_VERSION=3.0.0
ARG PLATFORM_CLI_SHA256_AMD64=ffbf68b7a1d31c10991642fa512d2dd61d8dd3716401b847136edc5f10dc1638
ARG PLATFORM_CLI_SHA256_ARM64=4dcfd41b2a485898c6d3b9e61f6d0a74fcb57b51f8a60372db89968dd17da345
ARG FOUNDRY_VERSION=v1.10.1
ARG FOUNDRY_SHA256_AMD64=577ba5548f74748c7e75bd324a98084b8812b1a34001b5c9527c832975ad06bc
ARG FOUNDRY_SHA256_ARM64=a040ac0f6ec0953ede57a7a130d46b43f185a5167feb69856e37ef03710b230d
RUN set -eu; \
    arch=$(dpkg --print-architecture); \
    case "$arch" in \
      amd64) platform_sum=$PLATFORM_CLI_SHA256_AMD64; foundry_sum=$FOUNDRY_SHA256_AMD64 ;; \
      arm64) platform_sum=$PLATFORM_CLI_SHA256_ARM64; foundry_sum=$FOUNDRY_SHA256_ARM64 ;; \
      *) echo "unsupported architecture $arch" >&2; exit 1 ;; \
    esac; \
    cd /tmp; \
    curl -fsSLo platform-cli.tar.gz "https://github.com/ava-labs/platform-cli/releases/download/v${PLATFORM_CLI_VERSION}/platform-cli_${PLATFORM_CLI_VERSION}_linux_${arch}.tar.gz"; \
    echo "$platform_sum  platform-cli.tar.gz" | sha256sum -c -; \
    tar -xzf platform-cli.tar.gz platform; \
    install -m 0755 platform /usr/local/bin/platform-cli; \
    curl -fsSLo foundry.tar.gz "https://github.com/foundry-rs/foundry/releases/download/${FOUNDRY_VERSION}/foundry_${FOUNDRY_VERSION}_linux_${arch}.tar.gz"; \
    echo "$foundry_sum  foundry.tar.gz" | sha256sum -c -; \
    tar -xzf foundry.tar.gz cast; \
    install -m 0755 cast /usr/local/bin/cast; \
    rm -f platform-cli.tar.gz platform foundry.tar.gz cast; \
    platform-cli version; cast --version

ENTRYPOINT []
CMD ["sleep", "infinity"]
