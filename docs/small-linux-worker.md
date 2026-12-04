# A small Linux worker on the BEAM

The goal is to give an Erlang application a disposable Linux workspace for
running commands, compiling code and checking results. A coding agent benefits
when it can restore a prepared workspace and get an answer quickly. A CI queue
benefits when several independent builds can finish on the same host without
delaying the Erlang application that dispatched them.

For the maintained headless kernel, see [Use beam-linux](#use-beam-linux).
The sizing baseline below uses the upstream kernel.

## Run the upstream comparison

The small worker uses the shipping single-CPU Linux kernel, the read-only
AArch64 Alpine image and **64 MiB of configured guest RAM**. The kernel is
the same upstream Wasm used by the default Linux guest. The standard distro
boot defaults to 512 MiB, so pass the memory setting explicitly.

From the project directory:

```sh
make unit alpine
make shell
```

In the Erlang shell:

```erlang
{ok, Vm} = unkernel_beam:boot(#{distro => alpine, memory_mib => 64}).
{ok, #{exit_code := 0, stdout := <<"Linux aarch64\n">>}} =
    unkernel_beam:exec(Vm, "uname", ["-sm"], #{timeout => 90000}).
ok = unkernel_beam:stop(Vm).
```

The example boots a clean Alpine image. The benchmark also staged TinyCC,
headers and a pinned source archive into a writable guest workspace. It saved
that provisioned guest once and restored a separate worker for each job.
Keep the matching read-only Alpine disk with the snapshot. [Save and restore a machine](snapshots.md)

## What gets smaller

On the 24 GiB M5 Pro Mac mini, the 64 MiB guest passed five consecutive zlib
builds. In the single-build sweep the entire Erlang node peaked at **718 MiB
resident** with a 64 MiB guest and **1,696 MiB** with a 1 GiB guest. During a
32 MiB diagnostic run, Linux killed the compiler when it ran out of memory.
For this workload, lowering the guest allocation saved host memory while
keeping the job runnable.

Median time to the first successful command was **6.37 s from cold boot** and
**1.72 s from a prepared snapshot**. With ten active workers, the same mini
finished **5.23 builds per minute**. Use these as comparison points for this
particular checkout and toolchain. Size a different repository using its actual
build and test commands. [Performance and worker sizing](performance.md)

## Package the upstream kernel

The [Makefile](https://github.com/benoitc/unkernel_beam/blob/main/Makefile)
records the upstream release and the SHA-256 of the extracted
`package/dist/unkernel.wasm`. Running `make fetch` verifies an existing
`priv/unkernel.wasm`. If it is missing or differs, the fetcher stages a fresh
copy and installs it only after its digest matches. When changing releases,
check the candidate against the upstream release artifact, update both pins,
regenerate the function list with `make hot`, and run the boot and restore
suites. [Upstream kernel releases](https://github.com/pithings/unkernel/releases)

Use `make kernel-artifact` to package the portable Wasm and the optimized
unit for the deployment runtime. The application reads them from its
`priv/` directory. Fetch the distro image separately with `make alpine`.
[Deployment guide](getting-started.md#keep-a-linux-kernel-for-deployment)

## Use beam-linux

The project maintains a separate Linux configuration for headless workers.
It builds Linux and kwemu from pinned source, removes desktop hardware drivers
and bundles a release initramfs without an SMP conversion patch. The guest
reports a kernel release containing `-beam-linux`. The measurements above
were collected with the upstream comparison kernel.

Run `make beam-linux-worker` on the target OTP platform to package our
checked-in beam-linux Wasm with a matching optimized unit. Use `CHECK_WORKER=1`
to run the guest boot, restore and Alpine suites against that package. To
rebuild Linux itself run `make beam-linux` on a Linux build host.
[Kernel build and maintenance instructions](../kernel/beam-linux/README.md)

### Kernel measurements

The beam-linux Wasm is 8,658,288 bytes, compared with 12,692,003 bytes for the
upstream release. This is a **31.8% reduction in the portable file**. Its archive, including the resolved configuration and source metadata,
is 3,228,887 bytes. The target-specific optimized unit is built separately.

The checked-in `7.3.4-beam-linux+` build passed 28 boot, restore and Alpine
tests on the M5 Pro Mac mini with erlang_wasm 0.18.1 and the native extension
disabled. A 64 MiB guest reached its first successful command in **5.00 s**
cold and **1.13 s** after restore. Saving the prepared workspace took **175 ms**
and wrote **6.13 MiB**. A cold zlib job took 79.94 s after setup. Three clean
jobs after restore had a median of 82.03 s. All four produced the same
executable digest. Peak whole-node RSS was 732 MiB in the cold build run and
638 MiB in the restored run. Cold and restore readiness each have one timed
observation for this binary.

### Earlier side-by-side comparison

The following timings were collected before the guest release suffix changed to `-beam-linux`.
A matched run on the 24 GiB M5 Pro Mac mini used the same host Erlang
modules, erlang_wasm 0.18.1, OTP 29, Alpine disk, 64 MiB per guest and
offline zlib fixture for both kernels. Each kernel used its own full-quality
unit and its own snapshot. Both units compiled the same 329 named functions
at the corresponding indexes in that kernel.

| Observation | Headless worker | Upstream |
|---|---:|---:|
| Cold boot to first successful command | 5.24 s | 5.34 s |
| Restore to first successful command | 1.18 s | 1.23 s |
| First cold build, excluding setup | 87.55 s | 84.54 s |
| Median of three clean builds after restore | 89.59 s | 90.16 s |
| Peak whole-node RSS, cold build run | 691 MiB | 748 MiB |
| Peak whole-node RSS, restored run | 636 MiB | 659 MiB |

All eight builds produced the same executable digest. The beam-linux worker also
passed all 28 boot, restore and Alpine integration tests on the Mac mini.
These single-worker trials establish a smaller artifact and comparable build
times on this host. The fleet measurements in the performance guide apply
to the upstream kernel.
