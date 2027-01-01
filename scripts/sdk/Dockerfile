FROM debian:bookworm-slim

# The host tool set an OpenWrt SDK needs to build one package. The SDK
# brings its own cross toolchain; everything here is for the build
# system itself. A missing host tool is added here, never worked around
# in the package.

RUN apt-get update && apt-get install -y --no-install-recommends \
		build-essential \
		gawk \
		gettext \
		git \
		libncurses-dev \
		zlib1g-dev \
		libssl-dev \
		xsltproc \
		file \
		wget \
		unzip \
		python3 \
		python3-distutils \
		rsync \
		zstd \
		ca-certificates \
	&& rm -rf /var/lib/apt/lists/*

WORKDIR /work
