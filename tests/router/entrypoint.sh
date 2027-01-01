#!/bin/sh
# The "router": the package files are mounted read-only at /pkg, as if the
# .apk were installed. Link them to where the package puts them, then idle.
mkdir -p /usr/libexec
ln -sf /pkg/usr/bin/fvunlock /usr/bin/fvunlock
ln -sfn /pkg/usr/libexec/fvunlock /usr/libexec/fvunlock
exec sleep infinity
