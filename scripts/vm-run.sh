#!/bin/sh
set -eu
if [ "$#" -eq 0 ]; then
    echo "usage: $0 REMOTE_COMMAND" >&2
    exit 2
fi
exec ssh -o BatchMode=yes -o ConnectTimeout=10 \
    -o HostKeyAlgorithms=+ssh-rsa -c aes128-ctr \
    -o HostKeyAlias=vim-d49209a9-8669-44f4-90b2-c14785e112f3 \
    -p 2222 -l milena 127.0.0.1 "$@"
