# Set up the `.ccqemu` handler on Debian

One `binfmt_misc` rule handles any x86-64 ELF named `*.ccqemu`, regardless of application. Before creating a rule, inspect `/proc/sys/fs/binfmt_misc/` for `extension .ccqemu` and `/etc/binfmt.d/` for a registration with extension field `ccqemu`. Reuse, repair, or migrate the existing rule; keep only one rule for `.ccqemu`.

With permission, install `qemu-user` if `/usr/bin/qemu-x86_64` is missing. If APT enabled a generic x86-64 binfmt rule, check that ordinary unsuffixed x86-64 binaries still run natively; keep the suffix rule for this workflow.

```sh
sudo apt install qemu-user
```

Use these files for the shared registration. If migrating an existing rule, retain recoverable copies of its config and handler until the new rule is verified with a wrapped binary.

`/etc/binfmt.d/ccqemu.conf`:

```text
:ccqemu:E::ccqemu::/usr/local/libexec/ccqemu:P
```

`/usr/local/libexec/ccqemu`:

```sh
#!/bin/sh
f=$1; a0=$2; shift 2
exec /usr/bin/qemu-x86_64 -cpu max -0 "$a0" "$f" "$@"
```

The kernel inserts the ELF path before the preserved `argv[0]`. The handler passes that original value to QEMU with `-0`.

```sh
sudo chmod 755 /usr/local/libexec/ccqemu
sudo systemctl restart systemd-binfmt.service
cat /proc/sys/fs/binfmt_misc/ccqemu
```

Require `enabled`, `flags: P`, and `extension .ccqemu`. If registration fails, inspect `systemctl status systemd-binfmt.service proc-sys-fs-binfmt_misc.mount` and `journalctl -b -u systemd-binfmt.service` before changing any other rules.
