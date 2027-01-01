FROM alpine:3.21

# BusyBox ash is the router's shell; these are the package's two runtime
# dependencies, from the same upstream versions OpenWrt 25.12 ships.
RUN apk add --no-cache openssh-client openssh-keygen sshpass

COPY entrypoint.sh /entrypoint.sh
CMD ["/entrypoint.sh"]
