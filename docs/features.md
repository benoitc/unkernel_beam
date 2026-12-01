# Features to come

This page lists work that is known and not done yet, and where each piece
would start. Read it before you pick one up, and remove an entry once its
work is merged.

## A faster snapshot writer

`uk_snapshot` compresses the file. Written uncompressed
(`erlang:term_to_iovec/1`), a save takes 2 to 3 ms instead of 61 to 87 ms
and a `stop => true` snapshot returns in about half the time, for a file
5.6 to 5.9 times larger (19 MB instead of 3.4 MB for the base system);
restores do not change. Measured on macOS, where the sync does not reach
the disk: measure on Linux, where it does, before offering it as an
option of `snapshot/3`, compressed staying the default.

## Boots and restores that take one time or another

A restore takes about 1.3 s or about 1.8 s, whatever the file, in runs a
fresh VM each (base system, M5 Pro, idle), and a compiled boot reaches the
prompt in about 3.1 s or about 3.9 s. Reading the file and writing
its pages take under 50 ms together, so the difference is elsewhere in
`start/1` of `uk_vm`: time the compile, the unit preload and the
instantiation to find it.

## A JIT that runs compiled

With `jit => true`, `uk_jit` compiles the blocks the emulator hands it and
puts them in the kernel's table, but erlang_wasm interprets every call
from one instance into another, and compiles a module only after an
outermost call returns, which a block never gets. Blocks then run about
2.7 times slower than the emulator's own loop. With those calls entering
compiled code, a 1 MiB `sha256sum` ran in 12 s against 29 s in its best
run, 8.7 s of it compiling. The rest is
erlang_wasm's: compiled calls into another instance, a compile for a
module only called that way, a compile in milliseconds rather than 0.7 s,
and room for hundreds of short-lived modules.

## FreeBSD: snapshots and shared directories

The FreeBSD kernel has neither parking nor a 9p client over vsock, so a
FreeBSD machine refuses snapshots (`kernel_cannot_resume`) and `mount/3,4`
(`enotsup`). Both are on freebsd-unkernel's own plan: park points in every
kernel thread loop (its Phase 5), and p9fs over a `kwvirtio` transport (its
Phase 4). For the first, the host's snapshots are kernel-neutral but for
`_end`, which a restore reads and the FreeBSD kernel does not export yet;
the second needs a virtio transport in `uk_host`. Watch the project, then
fetch a build that has them (new pins, `make hot KERNEL=freebsd`).
