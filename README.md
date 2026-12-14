# unkernel_beam

[unkernel](https://github.com/pithings/unkernel) is a real Linux kernel
compiled to one WebAssembly module, with aarch64 user programs emulated
inside it. Its own host is JavaScript. This project boots the same
`unkernel.wasm` from Erlang on
[erlang_wasm](https://github.com/benoitc/erlang_wasm) (default, pure Erlang),
[erlang_wasmtime](https://github.com/benoitc/erlang-wasmtime) (Wasmtime
NIF), or as C compiled ahead of time by
[wasm2nif](https://github.com/benoitc/wasm2nif) (opt-in NIF), and gives you
the kernel's console as a terminal.

[Website and demos](https://benoitc.github.io/unkernel_beam/) ·
[Guides and API reference](https://benoitc.github.io/unkernel_beam/docs/)

```text
base ~ # uname -a
Linux unkernel 7.3.8+ #bdb9ff8723eb Tue Dec  8 09:12:39 UTC 2026 aarch64 Linux
```

A running machine saved to a file, and a new one started from it
([Save and restore a machine](docs/snapshots.md)):

![A machine saved, then restored: its file, its clock and its host
directory are still there](https://github.com/benoitc/unkernel_beam/raw/main/docs/assets/snapshots.gif)

## Run it

You need Erlang/OTP 29, rebar3, and `npm` to fetch the kernel once. No C or
WebAssembly toolchain.

```sh
make fetch                   # downloads unkernel.wasm (13 MB) from npm, and the release's prebuilt build
make unit                    # compiles the kernel's boot code for erlang_wasm, once
make run                     # boots on erlang_wasm (default); Ctrl-] quits
make run BACKEND=wasmtime    # boots on erlang_wasmtime (no make unit needed)
make run BACKEND=nif         # compiles the kernel to a NIF once (C compiler, ~1 min), then boots on it
```

`make unit` is only for the `wasm` (`erlang_wasm`) backend. It is optional and
takes a few minutes and 7 GB of memory. With it the kernel boots on compiled
BEAM code; without it, it boots interpreted. Run it again after you upgrade
the kernel or erlang_wasm. A unit is built for a specific kernel and runtime.
On `wasmtime`, Cranelift compiles the kernel once per node in under a second
and shares it across machines. On `nif`, `make nif` compiles the kernel to C
once per kernel and host, and nothing is compiled when a machine boots.

Each release carries a prebuilt unit and NIF for Linux x86-64, Linux arm64
and macOS on Apple silicon, with OTP 29. On those hosts `make fetch`
downloads the one that fits, and `make unit` and `make nif` then have
nothing to do. It is used only when it was built from the pinned kernel,
for your erlang_wasm and OTP; otherwise you build here as before. On macOS
only the NIF is used: erlang_wasm loads a unit only on the exact system it
was built for, which there includes the macOS release. A unit or
NIF you built yourself is never replaced. `make fetch PREBUILT=0` fetches
the kernel only.

The unit builder reports cache hits, BEAM compiler pass timings, and elapsed
time every 15 seconds during a long run. Set `ERL_COMPILER_OPTIONS='[]'` to
hide the compiler pass timings.

## Choose a backend

Every machine picks its WebAssembly runtime with `backend => wasm | wasmtime |
nif` (or `BACKEND=nif`, `UNKERNEL_BACKEND=nif`, or application env
`{unkernel_beam, [{backend, nif}]}`). The default is `wasm`.

| | `wasm` (`erlang_wasm`) | `wasmtime` (`erlang_wasmtime`) | `nif` (`wasm2nif`) |
| --- | --- | --- | --- |
| Implementation | Pure Erlang (no Wasm NIF in the BEAM) | C NIF wrapping Wasmtime 51 (Cranelift) | The kernel compiled ahead of time to portable C11 and loaded as a NIF |
| Isolation and scheduling | Runs as ordinary BEAM processes, preempted by reductions, no native code in the VM address space | One OS thread per instance; guest traps become Erlang error terms and schedulers never wait, but native code runs in the VM process | Guest code runs on dirty CPU schedulers and returns to Erlang on every host call; no JIT and no executable memory mapped at run time, but native code runs in the VM process |
| Task switching | One Erlang process per kernel task | One Erlang runner process switching OS-level `StoreFiber` stacks | One Erlang runner process switching wasm2nif fibers |
| Boot and runtime speed | Seconds to tens of seconds (needs `make unit` for compiled BEAM code) | ~0.6 s from a fresh node to the first command (the Cranelift compile included), near-native Cranelift execution | ~0.14 s from a fresh node to the first command; emulated programs 11 to 17% slower than on `wasmtime` |
| Memory per machine | Higher BEAM heap footprint across parked task processes | Lower BEAM memory: one shared compiled module and one linear memory | Lowest: guest memory is mapped on demand, and the compiled kernel is shared code |
| kwemu guest JIT (`jit => true`) | Supported (shares kernel memory and indirect function table across instances) | Refused (`{jit, unsupported_on_wasmtime}`); the kernel and kwemu are already Cranelift-compiled native code | Refused (`{jit, unsupported_on_nif}`) |
| Build requirements | Erlang/OTP and rebar3 only | Adds a C compiler and `curl` (downloads pinned Wasmtime C API once) | Adds a C compiler and `make nif` (about a minute per kernel), or a kernel artifact that carries the NIF |
| Snapshots (`uk_snapshot`) | Portable to every backend | Portable to every backend | Portable to every backend |

Pick `wasm` when you want pure-BEAM fault isolation with no native runtime in
the node, or when testing kwemu's table-based guest JIT. Pick `wasmtime` when
you want fast cold starts, low BEAM memory per machine, or CPU-heavy guest
workloads (Linux/Alpine packages, Python, FreeBSD). Pick `nif` for the same
reasons when the host forbids JIT or executable mappings, or when boot and
restore time matter most. [Performance](docs/performance.md#the-compiled-kernel-nif)

```erlang
{ok, Vm1} = unkernel_beam:boot(#{backend => wasm}),
{ok, Vm2} = unkernel_beam:boot(#{backend => wasmtime, distro => alpine, net => true}),
{ok, Vm3} = unkernel_beam:boot(#{backend => nif, kernel => freebsd}).
```

To boot Alpine or Debian instead of the base shell, name it. Its image is
fetched once from the unkernel release that goes with the kernel:

```sh
make run DISTRO=alpine                  # 4 MB; debian is 78 MB
make run DISTRO=alpine DATA=data.img    # keep its changes in data.img
make run DISTRO=alpine NET=1            # with a network: apk add works
make run DISTRO=alpine NET=1 JIT=1 MEMORY_MIB=1024  # guest JIT and 1 GiB RAM
make native-unit && make run DISTRO=alpine MEMORY=native  # guest memory in erlang_wasm's native library
```

To boot FreeBSD instead of Linux, fetch its kernel and its minimal image
from the freebsd-unkernel project, and build its compiled code too:

```sh
make freebsd unit                      # 5 MB and 52 MB, pinned by hash
make run KERNEL=freebsd                # FreeBSD 16.0-CURRENT, arm64 programs
```

To open a shell on a guest from a web browser, with a page and a WebSocket
served by Livery, see [Open a guest shell in a web browser](docs/web-shell.md).

Or put the console on a TCP port and connect from any terminal:

```sh
make tcp
socat -,raw,echo=0 TCP:127.0.0.1:2323
```

From a shell, `unkernel_beam:start(#{console => stdio})` boots and blocks
until the kernel stops or you quit. It also takes `memory_mib` (128 unless
set, 512 with a distro; keep it a power of two, which erlang_wasm holds in
one piece that compiled code reaches faster), `cmdline` for extra kernel
arguments, `distro`, `disks` and `data` for disks, and `net` for a
network.

## Build the beam-linux worker

Run `make beam-linux-worker` on the target OTP platform to package our
checked-in headless kernel with its optimized unit. This writes
`_build/beam-linux/beam-linux-worker.tar.gz`. To rebuild the portable kernel from the
pinned Linux sources and our configuration on Linux, run `make beam-linux`.
[beam-linux configuration and build](kernel/beam-linux/README.md)

To boot the custom kernel, send a job to the guest or start an agent over
pipes, see [Use beam-linux as an embedded Linux worker](docs/embedded-linux-worker.md).
To install tools once and reuse them offline, [create a Python data image](docs/alpine.md#create-a-reusable-data-image).
Python and other local clients can [manage workers over a Unix-domain socket](docs/embedded-linux-worker.md#drive-a-worker-from-python-over-the-control-socket).

## Package the upstream Linux kernel for deployment

Run `make kernel-artifact` to fetch the pinned kernel, build or reuse its
optimized unit, and write `_build/kernel-artifacts/linux.tar.gz`. When `make
nif` has built the kernel's NIF from the same kernel, the archive carries
`priv/uk_linux_nif.so` and `priv/uk_linux_nif.beam` too, for hosts of the
same architecture that have no C compiler. You can
also download the `unkernel-linux-…` artifact from a GitHub Actions CI run
after its Linux boot and restore tests pass.

Extract the archive and run `shasum -a 256 -c SHA256SUMS` in the extracted
directory. Install `priv/unkernel.wasm` and `priv/unkernel.wasm.unit` together
in the `unkernel_beam` application's `priv/` directory. The Wasm kernel is
portable. Build the optimized unit on a platform matching the deployment's
architecture, OTP and erlang_wasm version. [Deployment guide](docs/getting-started.md#keep-a-linux-kernel-for-deployment)

To boot the 64 MiB Alpine configuration, follow [A small Linux worker on the BEAM](docs/small-linux-worker.md).
For agent and CI workloads, see [Performance and worker sizing](docs/performance.md)
for measured startup times, host memory use and build throughput.

## Use it from Erlang

`unkernel_beam` gives you the machine the way the JavaScript SDK's
`createKernel()` does: you boot it, read and type at its console, run
programs in it, open byte streams to it and share host directories with it.

```erlang
{ok, Vm} = unkernel_beam:boot(#{}),
{ok, #{stdout := Out, exit_code := 0}} = unkernel_beam:exec(Vm, "uname", ["-a"]),
ok = unkernel_beam:mount(Vm, "/mnt/host", "/tmp/share"),
{ok, #{stdout := Files}} = unkernel_beam:exec(Vm, "ls", ["/mnt/host"]),
ok = unkernel_beam:stop(Vm).
```

| JavaScript SDK | Erlang |
| --- | --- |
| `createKernel(opts)` | `unkernel_beam:boot/1` |
| `vm.output`, `vm.onOutput` | `subscribe/1`: `{unkernel_output, Vm, Bytes}` |
| `vm.write`, `vm.resize` | `write/2`, `resize/3` |
| `vm.exited` | `{unkernel_exit, Vm, Code, Reason}` |
| `vm.exec(file, args, opts)` | `exec/3,4` |
| `vm.spawn(file, args, opts)` | `spawn/1,4`, then `uk_tty` |
| `vm.connect(port)` | `connect/2,3`, then `uk_vsock` |
| `vm.vsock.listen`, `vm.vsock.connect` | `vsock_listen/2`, `vsock_connect/2,3` |
| `vm.mount(path, nodeFs(dir))` | `mount/3,4`, `unmount/2` |
| `createKernel({ distro, disks })` | `boot/1` with `distro`, `disks`, `data` |
| `createKernel({ net: directBackend() })` | `boot/1` with `net` |
| `kernel.snapshot()` | `snapshot/2,3` |
| `createKernel({ restore })` | `boot/1` with `restore` |

The guides go through each one:

- [Getting started](docs/getting-started.md): boot a machine from an Erlang
  shell and run a first program.
- [Run programs](docs/programs.md): `exec`, and programs on a pty or pipes.
- [Talk over vsock](docs/vsock.md): byte streams to guest programs, and to
  TCP ports in the guest.
- [Share files](docs/sharing-files.md): a host directory in the guest, over
  9p.
- [Boot a distro](docs/distros.md): Alpine or Debian, and a data disk that
  keeps their changes.
- [Use Alpine](docs/alpine.md): its programs, `apk` packages that last
  from one boot to the next, and host files.
- [Use the network](docs/network.md): DHCP, DNS, TCP and UDP through the
  node's sockets.
- [Boot FreeBSD](docs/freebsd.md): the FreeBSD kernel of freebsd-unkernel,
  its minimal image and a data disk.
- [Save and restore a machine](docs/snapshots.md): a running machine to a
  file, and new machines from it in a few seconds.
- [How it works](docs/how-it-works.md): the host, module by module.

`rebar3 ex_doc` builds them with the API reference into `doc/`.

## What to expect

It is slow, and it is Linux. A boot is the time from `boot/1` (or `make run`)
to the base system's shell prompt. It has two parts: the kernel starts in a
few seconds, then the base system's init scripts run, and every program they
start is aarch64 code that the kernel emulates. Programs you run with
`exec/3` wait for the boot, because the guest's terminal server starts once
the init scripts are done.

Measured on an idle Apple M5 Pro with OTP 29.1.3, erlang_wasm 0.16.0 and the
kernel of unkernel 0.3.0, three boots of each, from `boot/1`:

| step | compiled (`make unit`) | interpreted |
| --- | ---: | ---: |
| the kernel reaches `/init` | 1.6 to 2.4 s | 2.1 to 2.4 s |
| the shell prompt | 3.1 to 4.1 s | 23.5 to 25.6 s |
| the first `exec/3` answers | 4.2 to 5.1 s | 25.3 to 27.4 s |
| each `exec/3` after that | 34 to 39 ms | 0.37 to 0.41 s |
| a guest program connects to `vsock_listen/2` and sends a line | 61 to 68 ms | 0.71 to 0.82 s |
| `connect/2` to a guest `nc -l`, one line each way | 0.78 s | 1.5 to 1.7 s |
| `mount/3`, until the guest has mounted the directory | 44 to 59 ms | 0.34 to 0.38 s |
| the node's memory | about 1.9 GiB | about 2.2 GiB |

The compiled code, which `boot/1` loads before the kernel starts, is what
`make unit` builds from the functions in `priv/unkernel.hot`, drawn from
boot profiles and package lookups. `make hot` samples boots of the current
kernel. In the earlier measurements, a compiled boot reached the prompt in
about 2.9 s, and the node then took about 575 MiB. With
erlang_wasm 0.17.0, and the kernel's code outside its module cache, it took
3.2 s to 3.9 s and about 985 MiB, in six boots of each interleaved on the
M5 Pro, at a load of about 3.

A machine restored from a snapshot (`boot/1` with `restore`) skips the
kernel's start and the base system's. Its first program answered 1.9 s
after `boot/1`, against 5.2 s for a boot, and 2.4 s against 10.2 s for
Alpine: medians of four interleaved runs on the M4 Pro, each in a fresh
node, at a load of 6 to 13 ([Save and restore a
machine](docs/snapshots.md)).

A node runs several machines side by side, each one keeping one core busy
at most, and the machines running one kernel share its code. On the M5 Pro
at a load of about 3, with the compiled code, three machines booted at
once answered their first program 3.7 s to 4.4 s after `boot/1`, against
3.7 s for one booted alone, and the node used about 1.55 GB. `sha256sum`
of 256 KiB took 5.8 s to 6 s on each of the three at once, against 5.6 s
to 5.9 s on one. Eight machines took about 3.8 GB of the node.

Expect a slower machine to take longer. With the compiled code, the boot
suite, which boots seven machines and runs sixteen checks, takes 77 s on a
GitHub-hosted runner (`ubuntu-latest`), against 33 s on the M4 Pro at a
load of about 7. Building the compiled code takes 5 min 56 s on the
runner, which CI keeps until the kernel, its hot functions, erlang_wasm or
OTP change.

The kernel runs as WebAssembly on an interpreter written in Erlang, and every
user program is aarch64 code that the kernel's own emulator runs on top of
that. A profile of an interpreted boot from `/init` to the prompt, on the
kernel of unkernel 0.2.0, put 93% of the guest's time in that emulator's
run loop (`kw_run`), and under 2% in the kernel's own code. On the Erlang
side most of the rest was garbage collection: the interpreter allocated
about 1.2 GB a second.

## What the machine has

The base system that ships inside `unkernel.wasm`: busybox in an initramfs,
one CPU, 128 MiB of memory, a console, vsock, and the host directories you
share over 9p. With `distro` it boots Alpine or Debian instead, from a
read-only disk image under an overlay root, whose changes go to a data disk
or to memory. With `kernel => freebsd` it boots FreeBSD instead of Linux, on
its own minimal image ([Boot FreeBSD](docs/freebsd.md)). With `net` it has a network, which reaches what the Erlang
node reaches. Nothing else is attached: no display, input, sound, shared
memory, serial ports, USB, Bluetooth or camera, each of which the kernel
reports as absent at boot. The emulator's JIT is off unless you boot with
`jit => true`. It turns the blocks of a program that run often into small
wasm modules for the host to compile, which erlang_wasm runs
compiled. At startup the guest JIT probes fixed-width SIMD once per machine.
A successful probe lets kwemu emit Wasm vector instructions for guest code.
With the compiled code, on the M5 Pro at a load of about 3,
`seq 20000 | sort -r` took about 41 s with the JIT against 50 s without,
and `sha256sum` of 1 MiB 3.9 s against 20 s.

The compiled tier is on by default (`compile => true`), but on its own it
compiles nothing here: it compiles once enough calls into the module have
returned, and the kernel's calls never return. What it runs is the code
`make unit` built ahead of time, which `boot/1` loads before the kernel
starts.

## Test it

```sh
rebar3 ct                                           # no kernel needed, seconds
UNKERNEL_BOOT=1 rebar3 ct --suite uk_boot_SUITE     # boots the kernel, minutes
UNKERNEL_BOOT=1 rebar3 ct --suite uk_restore_SUITE  # saves it and restores it
UNKERNEL_DISTRO=1 rebar3 ct --suite uk_distro_SUITE # boots Alpine, minutes
UNKERNEL_FREEBSD=1 rebar3 ct --suite uk_freebsd_SUITE # boots FreeBSD, with make freebsd unit
```

The first run plays the guest's side of vsock, kwtty, 9p and the network
in the test itself, and works the disk server and the snapshot file on
scratch files. The second boots the kernel and drives it through the API,
network included. The third saves a booted machine, going on and
stopping, and restores each save. The fourth boots Alpine on a data disk,
then again on the same disk, then from a snapshot; it needs `make alpine`.
The fifth boots FreeBSD on a data disk, saves it and restores it, then
boots it again with the network; it needs `make freebsd` and its unit. CI
runs all five.

## License

2026 (c) Benoît Chesneau. The host is Apache-2.0; see
[LICENSE](https://github.com/benoitc/unkernel_beam/blob/main/LICENSE) and
[NOTICE](https://github.com/benoitc/unkernel_beam/blob/main/NOTICE).

`unkernel.wasm` is not in this repository: `make fetch` downloads it from the
unkernel npm package. It is unkernel's build, 2026 (c) Pooya Parsa, and
carries Linux and BusyBox (GPL-2.0) and unkernel's own code
(GPL-2.0-or-later). The host speaks the same protocols as unkernel's
JavaScript SDK, which is MIT; no SDK code is copied here.
