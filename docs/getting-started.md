# Getting started

This page takes you from nothing to a Linux machine you drive from an
Erlang shell: you boot it, run a program in it, share a directory with it
and stop it. Read it first; the other guides go deeper into each part.

## What you need

Erlang/OTP 29, rebar3, and `npm` to fetch the kernel once. No C or
WebAssembly toolchain.

```sh
git clone https://github.com/benoitc/unkernel_beam
cd unkernel_beam
make fetch    # downloads unkernel.wasm (13 MB) from npm, once
make unit     # optional: compiles the kernel's boot code, about two minutes, once
make shell    # compiles, then an Erlang shell with everything loaded
```

On Linux x86-64, Linux arm64 and macOS on Apple silicon, `make fetch` also
downloads the release's prebuilt build: the kernel's compiled code and its
NIF. `make unit` and `make nif` then finish at once. Anywhere else, or when
the build does not fit your kernel, erlang_wasm or OTP, they build here.

## Boot a machine

```erlang
1> {ok, Vm} = unkernel_beam:boot(#{}).
{ok,<0.139.0>}
```

`boot/1` returns once the kernel has started; it keeps booting in the
background. The machine is linked to your shell.

## Run a program

```erlang
2> {ok, #{stdout := Uname}} = unkernel_beam:exec(Vm, "uname", ["-a"]).
{ok,#{stdout =>
          <<"Linux unkernel 7.3.8+ #bdb9ff8723eb Tue Dec  8 09:12:39 UTC 2026 aarch64 Linux\n">>,
      stderr => <<>>,signal => undefined,exit_code => 0}}
3> io:put_chars(Uname).
Linux unkernel 7.3.8+ #bdb9ff8723eb Tue Dec  8 09:12:39 UTC 2026 aarch64 Linux
ok
```

The first program waits for the base system to boot: 2 to 3 seconds with
the kernel's compiled code (`make unit`), about 20 seconds without it, on
an Apple M5 Pro, and longer on a slower machine. Without it the shell may
say the command is taking a long time, which is expected. Later programs
do not wait for the boot.

## Share a directory

```erlang
4> file:make_dir("/tmp/share"), file:write_file("/tmp/share/hello.txt", <<"hello from the host\n">>).
ok
5> unkernel_beam:mount(Vm, "/mnt/host", "/tmp/share").
ok
6> unkernel_beam:exec(Vm, "cat", ["/mnt/host/hello.txt"]).
{ok,#{stdout => <<"hello from the host\n">>,stderr => <<>>,
      signal => undefined,exit_code => 0}}
7> unkernel_beam:exec(Vm, "sh", ["-c", "echo from the guest > /mnt/host/guest.txt"]).
{ok,#{stdout => <<>>,stderr => <<>>,signal => undefined,
      exit_code => 0}}
8> file:read_file("/tmp/share/guest.txt").
{ok,<<"from the guest\n">>}
```

## Talk to a shell on a pty

```erlang
9> {ok, Sh} = unkernel_beam:spawn(Vm).
{ok,<0.236.0>}
10> uk_tty:write(Sh, <<"echo $((6*7)); exit\n">>).
ok
11> flush().
Shell got {unkernel_tty,<0.236.0>,{output,<<"echo $((6*7)); exit\r\n">>}}
...
Shell got {unkernel_tty,<0.236.0>,{output,<<"42\r\n">>}}
Shell got {unkernel_tty,<0.236.0>,{exit,0}}
ok
```

The shell echoes what you typed, prints `42` and exits; the session ends
with its exit status.

## Watch and type at the console

```erlang
12> ok = unkernel_beam:subscribe(Vm).
13> ok = unkernel_beam:write(Vm, <<"ls /\n">>).
14> flush().
```

You get everything the console printed since boot first, then what comes,
as `{unkernel_output, Vm, Bytes}`.

## Run several machines

Call `boot/1` again for another machine. Each one has its own memory,
disks, console and network, and they run at the same time:

```erlang
15> {ok, Vm2} = unkernel_beam:boot(#{}).
16> {ok, #{stdout := <<"Linux\n">>}} = unkernel_beam:exec(Vm2, "uname", ["-s"], #{timeout => 600000}).
17> unkernel_beam:stop(Vm2).
```

A machine runs one task at a time, so it keeps at most one core busy.
The machines running one kernel share its code, which the node loads once.
Each machine adds about 350 MiB to the node with the kernel's compiled code
(`make unit`), and about 500 MiB without (Apple M5 Pro, the base system).
Give each machine its own data disk and its own console port: two machines
writing to one disk break its file system.

## Stop

```erlang
18> unkernel_beam:stop(Vm).
ok
```

## Choose a backend

Each machine chooses how its Linux kernel is run, its backend. Everything
else works the same with all three: the Linux guest, the functions on this
page, and saved snapshots, which you can restore with a different backend
from the one that saved them.

```erlang
{ok, A} = unkernel_beam:boot(#{}),                    % wasm, the default
{ok, B} = unkernel_beam:boot(#{backend => wasmtime}),
{ok, C} = unkernel_beam:boot(#{backend => nif}).
```

```sh
make run                    # wasm
make run BACKEND=wasmtime
make run BACKEND=nif
UNKERNEL_BACKEND=nif make shell   # the default for every boot/1 of the node
```

| | `wasm` (default) | `wasmtime` | `nif` |
| --- | --- | --- | --- |
| How the kernel runs | Run by Erlang itself: its busiest parts prepared in advance, the rest read step by step | Turned into native code while it runs, by the Wasmtime engine | Turned into native code once, when you build it |
| What you install | Nothing beyond OTP 29; `make unit` once makes it faster | A C compiler and curl | A C compiler; `make nif` once per kernel |
| First answer after starting | 2 to 3 s | 0.6 to 0.9 s | 0.14 s |
| A package search in Alpine | 25 s | 0.42 s | 0.47 s |
| Memory used, for a 512 MiB guest | About 1.1 GB | About 560 MiB | About 150 MiB |
| Code outside Erlang's safety net | No | Yes, generated while it runs | Yes, built in advance |
| Speeds up guest programs as they run (`jit => true`) | Yes | No | No |

Measured on an Apple M5 Pro. Choose `wasm` to keep everything inside
Erlang, `wasmtime` when guests run long, heavy programs, and `nif` to start
fast and use little memory, also on hosts that forbid generating code while
running.
[Performance](performance.md#the-compiled-kernel-nif) has the details.

## Boot on the compiled kernel

With the `nif` backend, [wasm2nif](https://github.com/benoitc/wasm2nif)
turns the Linux kernel into native machine code once, when you build it.
Use it when start and restore times matter, or on a host that forbids
generating code while a program runs: a machine answers its first command
in about 0.15 s, and nothing is generated while it runs. If `make fetch`
installed the release's prebuilt NIF, you have it already. Otherwise the
one-time build needs a C compiler:

```sh
make nif            # priv/uk_linux_nif.{beam,so}, about a minute
make nif-freebsd    # priv/uk_freebsd_nif.{beam,so}, for kernel => freebsd
```

Then ask for it per machine, or for the whole node:

```erlang
19> {ok, Vm3} = unkernel_beam:boot(#{backend => nif}).
20> unkernel_beam:exec(Vm3, "uname", ["-s"]).
{ok,#{stdout => <<"Linux\n">>,stderr => <<>>,signal => undefined,
      exit_code => 0}}
```

```sh
make run BACKEND=nif                  # builds the NIF first if needed
UNKERNEL_BACKEND=nif make shell       # every boot/1 without backend uses nif
```

- Without `make nif`, `boot/1` answers
  `{error, {kernel, Path, {nif_not_built, linux}}}`.
- The NIF knows the SHA-256 of the kernel it was built from. After a kernel
  upgrade without `make nif` again, `boot/1` answers
  `{error, {kernel, Path, {nif_kernel_mismatch, Details}}}`. A node keeps
  the module it loaded: restart it after rebuilding.
- `jit => true` is refused on `nif`. Snapshots move between `nif`, `wasm`
  and `wasmtime` in every direction.
- `make kernel-artifact` packs the NIF with the kernel when it was built,
  for hosts of the same architecture without a C compiler.

## The console as a terminal

To use the guest's shell directly instead, boot with the console on your
terminal (Ctrl-] quits):

```sh
make run
```

## Next

- [Run programs](programs.md): input, environment, programs on a pty.
- [Talk over vsock](vsock.md): byte streams to guest programs and TCP ports.
- [Share files](sharing-files.md): read-only mounts and what the guest can
  reach.

## Keep a Linux kernel for deployment

Each release carries the kernel packed for deployment, one archive per
platform, as `unkernel-linux-<platform>-otp29.tar.gz` (Linux x86-64, Linux
arm64, macOS on Apple silicon). Download the one for the machine you deploy
to from the release page:

```sh
gh release download v0.3.0 -R benoitc/unkernel_beam -p 'unkernel-linux-x86_64-linux-gnu-otp29.tar.gz'
```

Extract it into a staging directory and verify it there with
`shasum -a 256 -c SHA256SUMS`. Install the files under its `priv/` into
the application's `priv/` at release assembly time. The runtime reads
`unkernel.wasm` and `unkernel.wasm.unit` there, and `uk_linux_nif.so` and
`uk_linux_nif.beam` for `backend => nif`.

- The kernel Wasm is portable.
- The unit fits any machine with the same OTP release and erlang_wasm
  version, whatever its operating system or processor.
- The NIF fits only the platform in the archive's name.

For a kernel, an OTP release or a platform the release was not built for,
run `make kernel-artifact`. It fetches the pinned kernel, compiles the hot
functions with the runtime from `rebar.lock`, checks that the unit belongs
to this kernel and loads, packs the NIF when `make nif` built it, and
writes `_build/kernel-artifacts/linux.tar.gz`. Set `KERNEL_ARTIFACT` on the
make command line to keep the archive at another path.

For an Alpine worker, `make alpine` also fetches the pinned Alpine disk.
Prepared snapshots need that same disk available when restored.

Upstream's release workflow builds Linux and kwemu from source, bundles
the initramfs and publishes the kernel used by `make fetch`. The Makefile
pins that release. A change to the kernel pin also needs a matching hot
function list from `make hot`. [Upstream source build](https://github.com/pithings/unkernel/blob/3ef745b6d1bbe3c0af1f96cb0ed5591bf7ea2d56/.github/workflows/release.yml)
