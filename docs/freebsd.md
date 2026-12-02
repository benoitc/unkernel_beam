# Boot FreeBSD

This page shows you how to boot FreeBSD instead of Linux: the FreeBSD
kernel of [stass/freebsd-unkernel](https://github.com/stass/freebsd-unkernel),
compiled to WebAssembly as unkernel's Linux is, running FreeBSD/arm64
programs on the same aarch64 emulator. You need it when you want a FreeBSD
system and its tools. Expect minutes where Linux takes seconds: its rc
starts many programs, and every one of them is emulated.

## Get it

```sh
make freebsd   # priv/freebsd.wasm (5 MB) and priv/freebsd-minimal.uzip (52 MB)
make unit      # its compiled code, with Linux's: a few minutes, 9 GB of memory
```

Both files come from the project's page, `freebsd.deglitch.com`, checked
against the SHA-256 the Makefile pins. Without `make unit` the kernel boots
interpreted, and rc takes the better part of an hour.

## Boot it

```sh
make run KERNEL=freebsd
```

From Erlang:

```erlang
{ok, Vm} = unkernel_beam:boot(#{kernel => freebsd}),
{ok, #{stdout := <<"FreeBSD\n">>}} =
    unkernel_beam:exec(Vm, "uname", ["-s"], #{timeout => timer:minutes(15)}).
```

The console logs root in by itself. On an Apple M5 Pro, with its compiled
code, the first program answered 5.0 minutes after `boot/1` on a boot that
formatted a new data disk, and 6.2 to 6.4 minutes on one with the network,
which waits for DHCP. `exec/3` waits for it: give the first one a `timeout`
longer than the default five minutes.

## Keep changes

```erlang
{ok, Vm} = unkernel_beam:boot(#{kernel => freebsd, data => "freebsd.img"}).
```

The first boot makes `freebsd.img`, a blank disk of 8 GiB, written as a
sparse file. FreeBSD formats it on that boot and keeps there `/root`,
`/home`, `/var`, `/usr/local` and what changes in `/etc`. Without a data
disk they live in memory, and are gone when the machine stops. Run `sync`
before you stop the machine, as for Linux.

## Start from a saved machine

Boot it once, save it, then start new machines from the file in about a
second instead of five minutes:

```erlang
{ok, Vm} = unkernel_beam:boot(#{kernel => freebsd, data => "freebsd.img"}),
{ok, _} = unkernel_beam:exec(Vm, "true", [], #{timeout => timer:minutes(15)}),
ok = unkernel_beam:snapshot(Vm, "freebsd.snap", #{stop => true}),
{ok, Vm2} = unkernel_beam:boot(#{restore => "freebsd.snap"}).
```

The file says which kernel it ran, so the restore needs no `kernel`. On an
Apple M5 Pro the save took 0.3 s for a file of 6.7 MB, and the restored
machine answered its first program 0.8 to 0.9 s after `boot/1`. A snapshot of
FreeBSD works as one of Linux ([Save and restore a machine](snapshots.md)):
it records the data disk, and a restore refuses a disk written since.

## Notes

- FreeBSD 16.0-CURRENT, arm64 user space, with 512 MiB of memory unless you
  set `memory_mib`.
- `net => true` gives it the network, as for Linux: DHCP on `kwnet0`,
  through this node's sockets ([Use the network](network.md)).
- No shared directories yet: the FreeBSD kernel has no 9p client over
  vsock, and `mount/3,4` answers `{error, enotsup}`.
- The page names each file after its SHA-256 and keeps only its latest
  build. When it moves on, `make freebsd` fetches what did not change and
  refuses the rest, saying what the page holds: set the pins in the
  Makefile to that build, and if its kernel changed, make the hot list
  again with `make hot KERNEL=freebsd`.
- The kernel links GPL code. It is fetched, never committed; its sources
  are the commits the Makefile pins.
