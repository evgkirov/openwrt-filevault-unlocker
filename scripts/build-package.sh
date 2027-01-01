#!/bin/sh
# build-package.sh - build bin/fvunlock_<version>.apk with the OpenWrt
# SDK for the target this repo is for (ramips/mt7621, the ASUS RT-AX53U
# among others), entirely in Docker. The package is shell only
# (PKGARCH:=all), so any x86_64 SDK builds it.
#
#   ./scripts/build-package.sh              SDK_VERSION defaults to 25.12.7
#   SDK_VERSION=25.12.6 ./scripts/build-package.sh
#
# The SDK archive is discovered from the release directory and cached in
# .build-cache/; only the apk comes out, into bin/. Docker itself is not
# started, stopped or probed here: if it is down, start it first.

set -eu

cd "$(dirname "$0")/.."

SDK_VERSION=${SDK_VERSION:-25.12.7}
# The official downloads.openwrt.org crawled below 100 KB/s from CI; this
# Cloudflare-backed OpenWrt mirror serves the same tree.
TARGET_DIR="https://mirrors.cicku.me/openwrt/releases/$SDK_VERSION/targets/ramips/mt7621"
CACHE=.build-cache
IMAGE=fvunlock-sdk-builder

mkdir -p "$CACHE" bin

# The SDK archive name: discovered, not guessed (the gcc version in it
# changes between releases).
listing="$CACHE/ramips-mt7621-$SDK_VERSION.html"
curl -fsSL "$TARGET_DIR/" -o "$listing"
sdk_name=$(sed -n 's/.*href="\([^"]*openwrt-sdk-[^"]*Linux-x86_64\.tar\.zst\)".*/\1/p' \
	"$listing" | head -n 1)
[ -n "$sdk_name" ] || {
	echo "no openwrt-sdk-*Linux-x86_64.tar.zst in $TARGET_DIR/" >&2
	exit 1
}

if [ ! -f "$CACHE/$sdk_name" ]; then
	echo "downloading $sdk_name"
	curl -fL --retry 3 -o "$CACHE/$sdk_name.part" "$TARGET_DIR/$sdk_name"
	mv "$CACHE/$sdk_name.part" "$CACHE/$sdk_name"
else
	echo "cached: $sdk_name"
fi

docker build -t "$IMAGE" scripts/sdk

docker run --rm -e SDK_ARCHIVE="$sdk_name" -v "$PWD:/work" "$IMAGE" sh -exc '
	mkdir -p /sdk
	tar -C /sdk --strip-components=1 -xf "/work/.build-cache/$SDK_ARCHIVE"
	cd /sdk
	ln -sfn /work/package/fvunlock package/fvunlock
	# The SDK archive ships no .config; a default one has to be generated
	# once, or the build wants an interactive menuconfig.
	make defconfig
	make package/fvunlock/compile
	# The apk name is the 25.12 convention: name-version-rRELEASE.apk.
	set -- bin/packages/*/base/fvunlock-[0-9]*.apk
	[ -f "$1" ] || { echo "no apk was built" >&2; exit 1; }
	mkdir -p /work/bin
	cp "$@" /work/bin/
'

echo "bin/$(cd bin && ls fvunlock-[0-9]*.apk)"
