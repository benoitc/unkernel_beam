# Performance and worker sizing

The goal is to let an Erlang application run ordinary Linux command-line tools
on demand and keep serving its own requests while guests are busy. Two workloads
put different demands on the same host. A coding agent waits for its compiler
or test command before it can take the next step. A CI queue can trade a longer
wait for one build for more completed builds per hour.

## How long until the first result?

A useful startup measurement ends when a guest command succeeds. For an agent,
the time until the first job produces a verified result matters more. A prepared snapshot can save boot and setup time on every job.
Both paths below extract the same source, compile it and run its tests.

| Median over three fresh Erlang nodes per path | Cold boot and provision | Restore prepared workspace |
|---|---:|---:|
| First successful command | 6.37 s | 1.72 s |
| First verified build finished | 96.29 s | 89.51 s |

Saving the provisioned, idle guest took 182 ms once and wrote a 6.28 MiB
snapshot. Restore still needs the matching read-only Alpine disk. The clocks
start at the boot or restore request and exclude starting Erlang itself.
[Save and restore a machine](snapshots.md)

## How many workers should share one node?

Each worker below has one virtual CPU and 64 MiB of configured guest memory.
Every worker starts a clean build at the same time. Throughput uses the median
of three batch durations after all workers are ready. Peak RSS is the resident
memory of the entire BEAM process, including startup. Timer delay measures how
late an ordinary Erlang process woke beyond its requested 20 ms sleep during
builds. The table gives the worst batch's 99th percentile.

| Busy workers | Verified builds/min | Median time per build | Peak node RSS | Timer delay, p99 |
|---:|---:|---:|---:|---:|
| 1 | 0.65 | 92 s | 0.66 GiB | 1.06 ms |
| 2 | 1.32 | 91 s | 1.06 GiB | 1.05 ms |
| 4 | 2.49 | 96 s | 1.77 GiB | 1.06 ms |
| 8 | 4.51 | 106 s | 3.19 GiB | 1.07 ms |
| 10 | 5.23 | 114 s | 4.23 GiB | 4.16 ms |
| 16 | 5.98 | 159 s | 6.19 GiB | 7.52 ms |
| 24 | 5.48 | 260 s | 8.53 GiB | 7.81 ms |

**For this job on this host, start with ten active builds for agents and queue
the rest.** Ten delivered 87% of the highest observed throughput and finished
the typical build 45 seconds earlier than sixteen. **For a batch CI queue,
sixteen was the best count tested.** At 24, throughput fell and the median
build took over four minutes. Host memory pressure stayed normal throughout.
Counting how many guests fit in RAM would have missed that slowdown.

## The guest JIT on several machines

With `jit => true`, each block of guest code the JIT compiles becomes a
compiled module on the node, and the node holds 256 of them unless you
raise erlang_wasm's `max_compiled_modules`. One machine keeps about a
hundred blocks live, so one machine fits. Several machines with the JIT on
share the same 256 and run out: their blocks then take turns in the slots,
and the guests run slower than with the JIT off.

Raise the limit before the `wasm` application starts, in `sys.config`:

```erlang
[{wasm, [{max_compiled_modules, 1024}]}].
```

or on the command line: `erl -wasm max_compiled_modules 1024`. It is read
once per node; a change needs a restart.

Four Alpine machines with 512 MiB each, in one node, each running the
offline `apk search -x python3` of `bench/apk-search` at the same time
(Apple M5 Pro, OTP 29.1.3, erlang_wasm 0.26.0, load 2 to 12; second
round, three runs each):

| Guest JIT | Slots | Slots in use | Each lookup |
|---|---:|---:|---:|
| off | 256 | 8 | 24.0 s |
| on | 256 | 256 | 43.4 s |
| on | 1024 | about 520 | 26.4 s |

- With the JIT on and 256 slots the lookups took 1.8 times as long as with
  the JIT off.
- 1024 slots removed most of that, but four machines still did not gain
  from the JIT on this job. One machine alone did: 18.0 s against 22.5 s
  without it.
- With several machines on one node, either leave the JIT off or raise
  `max_compiled_modules`, and measure your own workload.

## How much memory does a worker need?

The 64 MiB guest passed five consecutive clean builds with at least 52.5% of
Linux-reported usable memory available at the busiest sample. At 32 MiB a job
was killed. On a diagnostic repeat the guest kernel logged its out-of-memory
killer terminating the compiler. In the single-build sizing sweep, increasing
guest RAM from 64 MiB to 1 GiB raised peak host RSS from 718 MiB to 1,696 MiB.
Build times were 83 and 82 seconds, respectively.

The writable workspace peaked at 11.89 MiB sampled. For this fixture, 24 MiB
is a reasonable initial workspace allowance. Measure the actual repository's
checkout, dependencies and outputs before assigning a quota.

## A native guest memory

By default the guest's memory is held in Erlang terms, and nothing in a
machine is native code. With `memory => native`, erlang_wasm keeps it in a
region its optional memory library maps. Use it when your guests spend their
time running programs, such as a package manager, a compiler or an
interpreter: the kernel emulates their processor, and that emulator works on
64-bit values, which the default memory makes costly.

```erlang
{ok, Vm} = unkernel_beam:boot(#{distro => alpine, memory => native}).
```

From a shell, build the kernel's compiled code for that memory once, then
ask for it:

```sh
make native-unit
make run DISTRO=alpine MEMORY=native
```

An offline `apk search` over Alpine's package index, which is all emulated
code, on the Mac mini, measured on erlang_wasm's `main` just before 0.20.0:

| | Default memory | `memory => native` |
|---|---:|---:|
| First lookup of a boot | 25.2 to 27.0 s | 21.0 to 22.3 s |
| Later lookups | 20.7 to 22.1 s | 17.9 to 19.7 s |
| Kernel started | 4.3 to 4.8 s | 3.4 to 3.5 s |
| Compiled unit | 14.7 MB, loads in 0.68 s | 6.4 MB, loads in 0.31 s |
| Peak node memory, 512 MiB guest | 1.15 to 1.17 GB | 0.59 to 0.60 GB |

- **What you trade.** The bounds of every access to that memory are checked
  by C code in erlang_wasm, not by Erlang. A defect there could crash the
  node, where a defect in the default memory raises in one process. Keep the
  default for guests you do not trust unless you have decided otherwise.
  [A native memory](https://hexdocs.pm/erlang_wasm/memory.html#a-native-memory)
- It needs the library, which `rebar3 compile` builds when there is a C
  compiler. Without it `boot/1` answers `{error, {memory, native, unavailable}}`.
- Without `make native-unit` the machine boots and runs interpreted, as any
  machine without its unit does.
- It is a host option: a snapshot saved on one kind of memory restores on
  the other. `unkernel_beam:prewarm(linux, native)` keeps the kernel and its
  native unit resident between machines.
- The peak memory row was measured on erlang_wasm's branch for the native
  memory, with the 329-function unit and before the runtime's last two
  changes; the others on its `main` with the 347-function unit.
  [Lookup benchmark](https://github.com/benoitc/unkernel_beam/blob/main/bench/apk-search/README.md)

## The compiled kernel (`nif`)

With `backend => nif` the kernel runs as C that `make nif` compiled ahead
of time, loaded as a NIF. Use it when a machine must answer soon after it
starts or is restored, when the node runs many machines and memory is the
limit, or when the host forbids a JIT. Use `wasmtime` when the guests run
long CPU-bound jobs and every percent counts.

```sh
make nif            # once per kernel and host, about a minute
make run BACKEND=nif
```

```erlang
{ok, Vm} = unkernel_beam:boot(#{backend => nif, memory_mib => 64}).
```

Measured on the Mac mini below, each figure from a fresh Erlang node:

| | `nif` | `wasmtime` | `wasm` |
|---|---:|---:|---:|
| First Linux command | 137 to 138 ms | 565 to 892 ms | 2.10 to 2.86 s |
| First command after a restore | 33 to 34 ms | 469 to 526 ms | 0.88 to 0.92 s |
| Offline `apk search`, later lookups | 466 to 475 ms | 421 to 425 ms | 25.5 to 25.6 s |
| Peak node RSS, 512 MiB Alpine guest | 153 to 154 MiB | 562 to 567 MiB | 1,093 to 1,113 MiB |

Workers of 64 MiB each running `seq 300000 | sha256sum` in a loop for two
minutes, one run per row:

| Busy workers | Backend | Jobs/min | Median job | Timer delay, p99 / max | Peak node RSS |
|---:|---|---:|---:|---:|---:|
| 1 | `nif` | 34.0 | 1.77 s | 1.09 / 1.21 ms | 125 MiB |
| 1 | `wasmtime` | 38.5 | 1.57 s | 1.09 / 1.17 ms | 538 MiB |
| 1 | `wasm` | 0.5 | 128 s | 1.05 / 1.16 ms | 625 MiB |
| 10 | `nif` | 218.5 | 2.79 s | 1.14 / 3.56 ms | 415 MiB |
| 10 | `wasmtime` | 260.5 | 2.31 s | 1.05 / 2.03 ms | 854 MiB |
| 10 | `wasm` | 5.0 | 143 s | 6.72 / 25.6 ms | 3,947 MiB |
| 16 | `nif` | 261.5 | 3.58 s | 3.53 / 11.5 ms | 611 MiB |
| 16 | `wasmtime` | 316.0 | 3.08 s | 1.34 / 6.25 ms | 990 MiB |
| 16 | `wasm` | 8.0 | 182 s | 1.84 / 6.15 ms | 6,178 MiB |

- **What you trade.** Emulated programs run 11 to 13% slower than on
  `wasmtime` alone, and 16 to 17% fewer jobs finish per minute at 10 and 16
  workers. Both run 50 to 70 times faster than `wasm`. In exchange there is
  no compile when a node starts, and guest memory is mapped only as the
  guest touches it.
- **Your other processes stay responsive.** The guest runs on dirty CPU
  schedulers and comes back to Erlang at every host call, and an idle guest
  holds no scheduler. With 10 busy workers a process sleeping 20 ms woke at
  most 1.14 ms late at p99. At 16 workers, more than this host's cores, the
  worst wake-up was 11.5 ms late.
- **Native code in the node.** As with `wasmtime`, a defect in the compiled
  kernel or its runtime could crash the node, where `wasm` raises in one
  process.
- **One build per kernel and host.** A kernel upgrade needs `make nif`
  again; `boot/1` refuses a NIF built from another kernel
  (`nif_kernel_mismatch`). `make kernel-artifact` packs the NIF for hosts
  of the same architecture without a C compiler.
- The figures are from OTP 29.1.3, erlang_wasm 0.22.0, erlang_wasmtime
  0.4.0 and wasm2nif 0.3.0, with the December 8 Linux kernel. The load was
  1.1 to 2.9 for the first table and rose to 17 during the worker runs,
  which caused it. `bench/backends` has the script and its gates.

## What was measured

The host was an Apple M5 Pro Mac mini with 24 GiB RAM and 15 BEAM schedulers,
using OTP 29, erlang_wasm 0.18.1 with the optional native extension disabled,
and the compiled unit for unkernel release `0.3.0-261130-3ef745b`. The guest
was AArch64 Alpine. Each timed job extracted a pinned zlib 1.3.1 checkout,
compiled 16 C translation units with TinyCC, linked the executable and ran
upstream's example test program. All 195 builds in the concurrency sweep
passed and produced identical executable hashes. [Pinned zlib test](https://github.com/madler/zlib/blob/51b7f2abdade71cd9bb0e7a373ef2610ec6f9daf/test/example.c)

These figures describe active builds on a shared host with uncontrolled OS
file caches. Network checkout, package downloads, browser tests and model
inference were outside the timed job. For another workload, measure the first
verified result, then increase concurrency while tracking completed jobs,
individual latency, whole-node RSS and scheduler delay. Stop increasing the
pool when throughput flattens or latency exceeds the application's budget.
