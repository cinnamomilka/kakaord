# Mavericks VM workflow

Target: OS X 10.9.5, x86_64, user `milena`, SSH port 2222 on `127.0.0.1`.

## SSH

```sh
ssh -o BatchMode=yes -o ConnectTimeout=10 \
  -o HostKeyAlgorithms=+ssh-rsa -c aes128-ctr \
  -o HostKeyAlias=vim-d49209a9-8669-44f4-90b2-c14785e112f3 \
  -p 2222 -l milena 127.0.0.1 'command'
```

The `scripts/vm-*.sh` wrappers preserve these options. `vm-sync.sh` mirrors the source to `/Users/milena/kakaord` using openrsync without `.git` or build products.

## Toolchain

- Use `/usr/bin/clang` and GNU Make; there is no full Xcode installation.
- `xcrun` reports SDK version 10.9 but `--show-sdk-path` is empty. Do not pass `-isysroot`; clang uses command-line-tools and system headers/frameworks.
- App flags: `-fobjc-arc -mmacosx-version-min=10.9`, frameworks Cocoa/Foundation/Security/CFNetwork, and `-lz` when needed.
- `/usr/bin/openssl` 0.9.8 cannot negotiate modern Discord TLS. Use CFNetwork/NSStream for TLS.

## Common commands

```sh
scripts/vm-sync.sh
scripts/vm-build.sh
scripts/vm-test.sh
scripts/vm-run.sh 'cd /Users/milena/kakaord && make probe-wss'
scripts/vm-launch.sh
```

The app writes diagnostic logs to `~/Library/Logs/Kakaord.log` on the VM. Never put tokens in the repository, logs, or chat.
