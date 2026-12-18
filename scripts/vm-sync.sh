#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
SSH_CMD="ssh -o BatchMode=yes -o ConnectTimeout=10 -o HostKeyAlgorithms=+ssh-rsa -c aes128-ctr -o HostKeyAlias=vim-d49209a9-8669-44f4-90b2-c14785e112f3 -p 2222 -l milena 127.0.0.1"
REMOTE=/Users/milena/kakaord
$SSH_CMD "mkdir -p '$REMOTE'"
rsync -az --delete \
    --exclude '.git' --exclude 'build' --exclude 'dist' --exclude '.DS_Store' \
    -e "$SSH_CMD" "$ROOT/" "milena@127.0.0.1:$REMOTE/"
