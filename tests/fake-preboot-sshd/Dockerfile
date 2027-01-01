FROM python:3.13-alpine

# ssh-keygen makes the two host keys the fake presents; paramiko serves them.
RUN apk add --no-cache openssh-keygen \
 && pip install --no-cache-dir "paramiko>=3.5,<4" \
 && mkdir /keys \
 && ssh-keygen -q -t ed25519 -N '' -C fake-host -f /keys/host \
 && ssh-keygen -q -t ed25519 -N '' -C fake-other -f /keys/other

COPY fake_mac.py /fake_mac.py

EXPOSE 22 8080
CMD ["python3", "-u", "/fake_mac.py"]
