# How it works

This page is for you if you want to change the host or understand why it
is built the way it is. You do not need it to use the API. It explains how
an Erlang host runs a kernel that was written for a JavaScript host, then
names the module that does each part and the test that checks it.

## The kernel and its host

`unkernel.wasm` is Linux 7.3 compiled to one WebAssembly module, with an
emulator for aarch64 user programs inside it. It imports 83 functions: WASI
for its console, clocks and initrd, and an `unkernel` interface for the
context switch and the devices. Whoever provides those functions is the
host. The SDK's host is JavaScript; this one is Erlang, running on `wasm`
(`erlang_wasm`, pure Erlang, default), `wasmtime` (`erlang_wasmtime`, Wasmtime
C API NIF) or `nif` (the kernel compiled to C by `wasm2nif`).

## Three backends: `wasm`, `wasmtime` and `nif`

All backends share the same Erlang device stack (`uk_console`, `uk_vsock`,
`uk_tty`, `uk_9p`, `uk_block`, `uk_net`, `uk_snapshot`) and the same host
import implementations (`uk_host`). `uk_backend` hides the small API
differences for loading, inspecting custom sections and imports, allocating
linear memory, and tearing down instances.

They differ in how guest code executes and how kernel tasks switch:

- On **`wasm` (`erlang_wasm`)**, each kernel task is an Erlang process calling
  into the same shared instance, and `wasm_switch_to` hands control from one
  process to the next (see below). Everything stays in pure Erlang with BEAM
  reduction preemption, optional ahead-of-time compiled `.unit` files, and
  cross-instance table sharing for `uk_jit`.
- On **`wasmtime` (`erlang_wasmtime`)**, the kernel is compiled once per node
  with Cranelift and cached in `wasmtime_module_cache`. Each machine owns one
  Wasmtime instance (one OS thread and one store) and one Erlang runner
  process. Each kernel task is a cooperative Wasmtime `StoreFiber` stack on
  that instance: `wasm_switch_to` returns `{suspend, {switch, Prev, Next,
  IsNew, PrevDead}}` to the runner, which parks or drops the fiber
  (`wasmtime:drop_fiber/2`) and starts (`wasmtime:start_fiber/4` on
  `ret_from_fork`) or resumes (`wasmtime:resume_fiber/4`) the next one without
  a gen_server round-trip or extra BEAM processes. Because Wasmtime keeps one
  store per instance and does not share tables across stores, `jit => true` is
  refused on `wasmtime`; the kernel and kwemu interpreter already run as
  Cranelift-compiled native code.
- On **`nif` (`wasm2nif`)**, `make nif` compiled the kernel to C ahead of
  time: `priv/uk_linux_nif.so` and its Erlang module, which `uk_wasm2nif`
  loads on first use after checking that the module's SHA-256 is the
  kernel's. Every import is the same `uk_host` function as on the other
  backends (`erlang_imports => all`). Each machine owns one instance, whose
  linear memory the NIF maps on demand, and one runner process. The kernel's
  tasks are wasm2nif fibers, stacks of their own in C, and the runner drives
  them with the same loop as on `wasmtime` (`dispatch_fiber` in `uk_vm`). A
  fiber runs on a dirty CPU scheduler until its next host call, which comes
  back to the runner as `{host_call, ...}`; the runner runs the Erlang
  function and resumes the fiber. An idle kernel waits in `poll_oneoff` in
  the runner's `receive`, so it holds no scheduler. `stop/1` kills the
  runner, which cancels the fiber within microseconds, and waits for its
  exit before it frees the instance. `jit => true` is refused.

Because snapshots only record guest linear memory and host device state (never
Erlang processes or fiber stacks), a snapshot saved on one backend restores
cleanly on any other.

## A task is a process (`wasm` backend)

Under JavaScript, each kernel task runs on a stack of its own, and
`wasm_switch_to` suspends one stack and resumes another, through JSPI.

Here each task is an Erlang process calling into the same instance. A
switch hands control from one process to the next, so exactly one of them
runs wasm at a time. A new task starts by calling the `ret_from_fork` export
in a new process.

A task gets the instance in its closure when it starts. The kernel's code
is loaded once for the node, in erlang_wasm's module cache (`wasm:load/1`),
which keeps it in `persistent_term`, and every machine running that kernel
instantiates it from there. A spawn or a collection copies nothing that is
in `persistent_term`, so a task copies only the instance's own part,
about 1 MiB, in about 0.2 ms. The function bodies the tasks lower go there
too, once for the node.

Compiled outside the cache, the function bodies were the instance's own.
Copied into each task's heap (about 420 MiB a task), they made the
collections three quarters of the boot. Put in `persistent_term` with each
machine's instance instead, they took about 200 MB a machine of an area of
1 GiB, and the node aborted at its fifth machine.

A task also starts with a 32 MiB heap: the interpreter allocates about
1.2 GB a second, and a smaller heap is collected so often that the boot
takes two and a half times as long.
A kernel that runs its compiled unit interprets little, and its tasks
start with 8 MiB: programs run about 1% slower than with 32 MiB, and each
machine takes less of the node.

Each machine is a `uk_vm` process of its own, with its own tasks, so a
node runs several side by side. A task keeps its machine's pid and the
instance in its process dictionary.

erlang_wasm keeps an instance's globals and tables with the call that runs
them and writes them back at its end. So the task that parks commits them
(`wasm_instance:commit_inflight/0`) and the one that resumes reads them
back (`wasm_instance:refresh_inflight/0`). This is how erlang_wasm runs the
Component Model's cooperative threads.

## Idle, interrupts and input

The kernel's idle loop calls `poll_oneoff` with a clock deadline. The host
blocks the idle task in a `receive` until the deadline, or until something
arrives: a key typed at the console, or a packet for the guest.

Interrupts are bits in a word of guest memory, the IRQ word. When input or
a packet arrives, the machine records the bit and wakes the idle task. The
running task writes the bits into the IRQ word inside one of its host
calls, so nothing writes guest memory while wasm runs.

## vsock

vsock is the device everything else uses. The guest's driver hands each
packet it sends to the host's end, `uk_vsock`, which speaks the SDK's
protocol: the host is CID 2, a connection is opened with a request and a
response, and each side tells the other how much it may send (credit).
Packets for the guest wait in a queue on the machine and raise the vsock
bit of the IRQ word; the driver reads them one at a time.

## Programs run through kwtty

The base system's inittab starts `kwbox tty serve` on vsock port 1022.
`uk_tty` is its client, as the SDK has one. One OPEN frame names the
program, its arguments, environment and user, and asks for a pty or pipes.
Then frames carry the bytes each way, window sizes, signals and, at the
end, how the program exited. `connect/2` uses the same server: an OPEN
frame with a TCP port makes kwtty connect to that port in the guest, and
the vsock connection then carries the TCP stream.

## Files are served over 9p

`uk_9p` serves 9P2000.L on vsock port 564. `mount/3` adds an export and
runs `kwbox 9p NAME PATH` in the guest, through kwtty. kwbox connects to
port 564 and gives the connection to the kernel's 9p file system, which
then sends a request here for every file operation under `PATH`.

Each request walks its path from the shared directory one name at a time
and checks that no directory on the way is a symbolic link. That keeps the
guest inside the shared directory, even if it swaps a directory it already
walked for a link to `/`. A request that changes a mode, a size or times
also checks the file's own name, since the host calls behind them follow
a link there, and a size goes through the open file when there is one.

## Disks

The kernel finds its disks once, at boot: it asks `block_info` for disk
0, 1 and on until an answer is negative, and names them `/dev/wda`,
`/dev/wdb` and so on. `uk_vm` opens them before `_start`, in the order
the SDK attaches them: the distro, the caller's own, the data disk.

The guest does not go by those names. The base system's `/init` mounts the
disk labelled `kwroot` read-only as the lower layer of an overlay root, and
the one labelled `kwdata` on `/data`, which then holds the overlay's upper
layer. The kernel command line stays as it is.

Each request reads its description and its pieces of guest memory inside
the host call, and completes there, as the SDK's Node host does: the
kernel then needs no interrupt for it. `uk_block` holds the files, since a
raw file can only be used by the process that opened it and a request
arrives in whichever task is running.

## The network

The guest's network device moves whole Ethernet frames. What the guest
sends goes to `uk_net`, which is everything at the other end of the wire:
it answers ARP for the subnet, DHCP with the guest's one address, DNS from
the host's resolver, and pings to the gateway. Each TCP connection is a
`uk_net_tcp` process: the guest's SYN becomes a host connect, and the
SYN-ACK goes out only once it succeeds, so a refused host is a refused
connect in the guest. Each UDP flow is a connected host socket. Frames for
the guest queue on `uk_vm`, which raises the network's interrupt, as for
vsock. The guest's checksums are left partial by its device and never
checked; every frame the host builds has complete ones.

## Snapshots

A task's stack is an Erlang process stopped inside a host call, and no
process can be saved. The kernel brings its tasks to where that does not
matter: a park cycle (`/proc/kwpark`, or bit 8 of the IRQ word) stops each
one at a point where all of its state is in guest memory, then starts it
again on a fresh stack, which here is a new process at `ret_from_fork`.
`uk_vm` then drops the old one.

A snapshot is a cycle that ends in `wasm_snapshot_point`. There, with every
task parked and nothing running, `uk_vm` refuses if packets wait for the
guest, saves the shares' 9p sessions (`uk_9p:snapshot/1`: each export,
its fids and the vsock connection's counters, `uk_vsock:snapshot_state/1`)
and seals the disks (`uk_block:seal/1`). The task in the call copies the
memory but for the pages the kernel lists as free, and `uk_snapshot`
writes it with the few values the host held: the guest's clock, unread
console input, what the vsock driver said at its start, the machine's
options, each disk's identity and the shares. With `stop` the call never
returns, and the machine stops once the file is written. A refusal that
says to try again, packets in flight or a task that did not park, is
tried again by `uk_vm:snapshot/3` until its timeout.

A restore checks the kernel build and the disks, instantiates the kernel
as for a boot, writes the pages over the fresh memory, clears the free
pages the kernel image's data segments filled, offsets the monotonic clock
so the guest's goes on, and starts the first task at `kw_resume` instead
of `_start`. Before that, `uk_9p:restore/2` serves the shares again: each
session takes its connection over (`uk_vsock:adopt/3`) and opens its open
files again by path, and `wasm_driver_vsock_keep` tells the kernel to keep
those connections. The kernel resumes every parked task on a fresh stack,
steps its wall clock, reseeds its random numbers and resets every other
vsock connection. It asks about its connections once, on a thread of its
own, so a connection the host opens right after the restore may already be
one of them: `wasm_driver_vsock_keep` keeps it too. On a restored machine
the guest's packets that set a connection up (REQUEST and RESPONSE) are
handled before its send returns, so `uk_vsock` knows every such
connection by the time the kernel asks (`uk_vsock:owns/3`). Upstream's `.agents/kernel/parking.md` is the kernel's
side.

Writing the pages takes 20 to 30 ms of a restore (base system and Alpine,
on an M4 Pro), against 1.3 to 2 s for the whole of it. erlang_wasm can lay
a memory over an image instead and copy a page on its first write, which
would save those milliseconds and add a check to the guest's memory
accesses after it: not worth it here.

## The initrd and command line

They come from the module's `unkernel.initrd` and `unkernel.cmdline` custom
sections, as the SDK reads them.

## Two kernels

The host boots unkernel's Linux kernel, or with `kernel => freebsd` the
FreeBSD kernel of [stass/freebsd-unkernel](https://github.com/stass/freebsd-unkernel),
which runs FreeBSD/arm64 programs on the same aarch64 emulator. The FreeBSD
kernel imports 28 functions, all of them among the Linux kernel's, so the
host serves it as it is. What differs is in `uk_vm`'s kernel profile:

- It carries no custom sections: no initrd, command line or data-disk
  template. Its root is `freebsd-minimal.uzip`, a UFS image under
  geom_uzip, as the first disk, which its arguments name
  (`vfs.root.mountfrom=ufs:/dev/kwblk0.uzip`, kenv through the WASI
  arguments). Its data disk starts blank, and the image's `rc.d/kwdata`
  formats it on the first boot.
- It exports no `linux_banner`, and prints its own banner.
- It has no `kw_resume` yet, so a snapshot is refused
  (`kernel_cannot_resume`), and no 9p client over vsock, so `mount/3,4`
  answers `enotsup`. Both wait for upstream.

`make freebsd` fetches the kernel and the image from the project's page,
using the upstream deployment commit, source commits and file hashes pinned
in the Makefile.

## Boot and execution measurements

These host comparisons used an Apple M5 Pro Mac mini, OTP 29.1.3,
erlang_wasm 0.18.0, and the bundled Linux kernel with its compiled unit.
Each timing starts before the public API call. The boot measurements end
when the guest returns the expected output from `uname -s`.

| Comparison | Measurements |
| --- | --- |
| First command from a ready snapshot, three fresh nodes per side | 1.56 to 1.68 s cold, 174 to 187 ms with `prewarm(linux)` already complete. Preparing the holder took 1.37 to 1.39 s once. |
| Compiled task heap, three base-system boots per side | At the default 8 MiB floor the 28 task processes used 293 to 322 MiB combined. At 2 MiB they used 116 to 128 MiB. The per-boot median of seven subsequent commands went from 35 to 36 ms to 40 to 50 ms. |
| First kwtty connection, four interleaved runs per side | Retrying refused connections at 100 ms for the first 24 retries took 2.79 to 2.95 s to the first command, against 3.21 to 3.28 s with one-second retries. Attempts increased from 3 to 15 or 16. The one-second interval resumes on longer boots. |
| Guest JIT, eighteen separate SHA-256 commands over 64 KiB, two runs per side | The original host retained 111 block records for 73 to 75 live blocks. Releasing freed slots kept 74 to 75 records for 74 to 75 live blocks. Total command time was 18.7 to 19.6 s with reclamation and 19.2 to 19.5 s before. Cumulative compile bookkeeping increased from 71 to 79 ms to 140 to 162 ms. |

The task figures sum Erlang process memory. OS peak resident memory during
a cold load measures a different cost.

For the compiled profile experiment, start from the 329-function Linux
unit, run five short commands and SHA-256 over 256 KiB, and count calls
into interpreted function bodies after boot. Adding the sixteen most
frequently entered functions produced a 16,515,137-byte unit, up from
16,325,501 bytes. Across three interleaved runs per side the short command
took 35 to 36 ms with either unit. SHA-256 took 4.94 to 5.06 s with the
larger unit and 4.97 to 5.00 s with the existing one. In two fresh nodes
per unit, loading the candidate took 756 and 762 ms. Loading the shipped
unit took 747 and 748 ms. Both profiles peaked at
about 2 GiB OS RSS in these fresh-node runs. The profile stayed at 329
functions then.

The profile grew to 347 with erlang_wasm 0.20.0. The 18 additions were
emulator functions an offline `apk search` still ran interpreted, including
an add with an immediate, the
stores of 128 bits and of pairs, the conditional store, four SIMD helpers
and the eight slow paths of loads and stores. With that release's faster
compiled code they make the lookup 5 to 7% faster, on either kind of guest
memory, for a unit that is 3% larger and loads 4% slower.
[Lookup benchmark](https://github.com/benoitc/unkernel_beam/blob/main/bench/apk-search/README.md#the-18-functions-the-lookup-runs-interpreted)

### The compiled kernel (`nif`)

On the same M5 Pro, OTP 29.1.3, erlang_wasm 0.22.0, erlang_wasmtime 0.4.0
and wasm2nif 0.3.0, with the December 8 Linux kernel (`e33fa0c`) and its
compiled unit for `wasm`. Each figure is three fresh nodes, one per
backend in turn; the host's load was 1.1 to 2.9. `bench/backends` has the
script.

| From a fresh node | `nif` | `wasmtime` | `wasm` |
| --- | ---: | ---: | ---: |
| `boot/1` returns | 17 to 18 ms | 453 to 780 ms | 0.83 to 1.60 s |
| First `uname -s`, Linux | 137 to 138 ms | 565 to 892 ms | 2.10 to 2.86 s |
| First command, FreeBSD | 6.46 to 6.47 s | 5.82 to 6.83 s | 153 to 198 s |
| First command after a restore | 33 to 34 ms | 469 to 526 ms | 0.88 to 0.92 s |
| Offline `apk search`, later lookups | 466 to 475 ms | 421 to 425 ms | 25.5 to 25.6 s |
| Peak node RSS, 512 MiB Alpine guest | 153 to 154 MiB | 562 to 567 MiB | 1,111 to 1,113 MiB |

`wasmtime` and `nif` both run the kernel as native code; `wasmtime`'s
Cranelift code runs emulated programs about 11% faster, and `nif` saves the
compile, about half a second a node, and most of the memory. The FreeBSD
boot waits on its own rc scripts more than on the CPU.

### Guest SIMD

On the same M5 Pro, erlang_wasm 0.18.1 ran the December 2 Linux kernel
(`b033dc7`) with guest JIT enabled and a 367-function compiled unit.
The comparison varied the host capability mask between 19 and 51
(fixed-width SIMD). Each side used three fresh Erlang nodes in alternating
order. Each guest loop executed 262,144 AArch64 vector additions and
returned all four lanes for verification.

| Workload, median wall time | Mask 19 | Mask 51 |
| --- | ---: | ---: |
| Four 32-bit integer lanes | 2.476 s | 1.008 s |
| Four 32-bit floating-point lanes | 3.558 s | 3.928 s |
| SHA-256 over 256 KiB | 1.570 s | 1.689 s |

Integer additions were faster in every pair. The direction varied across
pairs for floating-point additions and SHA-256. All six guests returned
the expected lanes and digest and reported zero JIT compilation failures.

## Modules

| module | what it does | tested by |
| --- | --- | --- |
| `unkernel_beam` | the API: boot, console, programs, vsock, mounts, disks | `uk_boot_SUITE` |
| `uk_vm` | the machine: the instance, input, files, the vsock queue, parked tasks, snapshots and restores | `uk_boot_SUITE`, `uk_restore_SUITE` |
| `uk_backend` | which backend a machine runs on, and what differs between them | `uk_backend_SUITE` |
| `uk_wasm2nif` | the `nif` backend: the compiled kernel, checked against the kernel's bytes, and its instances | `uk_backend_SUITE`, every boot suite with `UNKERNEL_BACKEND=nif` |
| `uk_kernel` | a kernel kept resident between machines (`prewarm/1,2`): its module, and on `wasm` its compiled unit | `uk_boot_SUITE` |
| `uk_host` | the kernel's imports | `uk_boot_SUITE`, `uk_vsock_keep_SUITE` |
| `uk_jit` | the host side of kwemu's JIT, on `wasm` only (`jit => true`): compiles the guest's hot blocks and puts them in the kernel's table | `uk_jit_SUITE`, `uk_boot_SUITE` |
| `uk_console` | the console: stdio, a TCP port, a log, or none; its subscribers | `uk_boot_SUITE` |
| `uk_vsock` | the host's end of vsock: connections and listeners, and which ones a restored kernel keeps | `uk_vsock_SUITE`, `uk_vsock_keep_SUITE` |
| `uk_tty` | the kwtty client: sessions, `exec`, `connect` | `uk_vsock_SUITE` |
| `uk_9p` | the 9p server for shared directories, and its sessions in snapshots | `uk_9p_SUITE`, `uk_restore_SUITE` |
| `uk_block` | the disks' files, their write generations, and the data disk made from the kernel's template | `uk_block_SUITE`, `uk_distro_SUITE` |
| `uk_snapshot` | the snapshot file: writing it, reading and checking it | `uk_snapshot_SUITE`, `uk_restore_SUITE` |
| `uk_net` | the network: ARP, DHCP, DNS, ICMP, UDP flows, the TCP connections | `uk_net_SUITE`, `uk_boot_SUITE` |
| `uk_net_tcp` | one TCP connection of the guest, over a host socket | `uk_net_SUITE` |
| `uk_net_pkt` | frames: parsing, building, checksums | `uk_net_SUITE` |
| `uk_control` | managing machines from outside the node, over a Unix-domain socket, one JSON request a line ([embedded worker guide](embedded-linux-worker.md)) | `uk_control_SUITE` |

`uk_vsock_SUITE`, `uk_9p_SUITE` and `uk_net_SUITE` play the guest's side of
the protocol in the test, so they run in seconds and need no kernel. `uk_boot_SUITE` boots
the kernel and takes minutes; it runs when `UNKERNEL_BOOT=1` is set.
`uk_restore_SUITE` saves a booted machine and restores it; it also runs
when `UNKERNEL_BOOT=1` is set. `uk_distro_SUITE` boots Alpine on one data
disk, again, and from a snapshot; it runs when `UNKERNEL_DISTRO=1` is set.

## If you want to change something

- **A device the kernel asks for**: its import is in `uk_host`; what the
  absent devices answer is `absent/1` there. The SDK's own host
  (`dist/_chunks/core.mjs` in the npm package) is the reference for what
  each one expects.
- **The vsock protocol**: `uk_vsock`, then run `uk_vsock_SUITE`.
- **How a disk request is served**: `block_submit/2` in `uk_host`, then
  run `uk_distro_SUITE`.
- **What the network answers**: `input/3` in `uk_net`, and `uk_net_tcp`
  for TCP; then run `uk_net_SUITE`.
- **How programs start**: the OPEN frame is built by `open_payload` in `uk_tty`.
- **What a snapshot holds**: the map `uk_vm` builds in its
  `snapshot_taken` call, and its checks in `uk_snapshot`; a host value the
  restored kernel will not tell again goes in both, and `uk_vm`'s
  `start/1` gives it back. Then run `uk_snapshot_SUITE` and
  `uk_restore_SUITE`.
- **What the guest may do in a shared directory**: `uk_9p`, the `op/3`
  clauses for each request and `host/2` for the path check; then run
  `uk_9p_SUITE`.
