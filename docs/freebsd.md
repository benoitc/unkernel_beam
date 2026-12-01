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

Both files come from the project's boot page, checked against the build and
the SHA-256 the Makefile pins. Without `make unit` the kernel boots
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
code, the first program answered 4.9 minutes after `boot/1` on a boot that
formatted a new data disk, and 6.1 minutes on one with the network, which
waits for DHCP. `exec/3` waits for it: give the first one a `timeout`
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

## Notes

- FreeBSD 16.0-CURRENT, arm64 user space, with 512 MiB of memory unless you
  set `memory_mib`.
- `net => true` gives it the network, as for Linux: DHCP on `kwnet0`,
  through this node's sockets ([Use the network](network.md)).
- No snapshots and no shared directories yet: the FreeBSD kernel has
  neither parking nor a 9p client over vsock. `snapshot/2,3` answers
  `{error, kernel_cannot_resume}`, `mount/3,4` answers `{error, enotsup}`.
- The page keeps no versions. When it holds a new build, `make freebsd`
  refuses it until the pins in the Makefile are set to it, and the hot list
  is made again with `make hot KERNEL=freebsd`.
- The kernel links GPL code. It is fetched, never committed; its sources
  are the commits the Makefile pins.
