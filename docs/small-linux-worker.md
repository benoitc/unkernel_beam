# A small Linux worker on the BEAM

The goal is to give an Erlang application a disposable Linux workspace for
running commands, compiling code and checking results. A coding agent benefits
when it can restore a prepared workspace and get an answer quickly. A CI queue
benefits when several independent builds can finish on the same host without
delaying the Erlang application that dispatched them.

## Run the measured configuration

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

## Which kernel do we ship?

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

## When would a custom kernel be worth maintaining?

One small experiment is to build the same upstream revision with
`KW_SMP=0`. Upstream's release bundle includes a patch for constructing an
SMP kernel. Omitting that patch is a candidate for reducing download size.
Whether it reduces resident memory or startup time needs measurement. Keep
the guest RAM, Alpine disk, toolchain, host and job fixed for the comparison.
Generate the candidate's hot list and unit, then create its own prepared
snapshot. [Upstream build script for the measured release](https://github.com/pithings/unkernel/blob/3ef745b6d1bbe3c0af1f96cb0ed5591bf7ea2d56/kernel/build.sh)

Before adopting a candidate, record its upstream commit, config changes,
patches and build command under `kernel/linux/`. Require working command and
TTY sessions, vsock, 9P shares, networking, persistent storage, and a verified
build after restore. Compare compressed bytes, time to the first command and
finished job, host RSS and pool throughput across repeated runs. Adopt the
custom build only if it improves a deployment constraint enough to justify
owning the rebuild and compatibility tests. Until then the pinned upstream
kernel is the small worker's baseline.
