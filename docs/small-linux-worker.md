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

## Use the maintained headless kernel

The project maintains a separate Linux configuration for headless workers.
It builds Linux and kwemu from pinned source, removes desktop hardware drivers
and bundles a release initramfs without an SMP conversion patch. The guest
reports a kernel release containing `-unkernel-beam`. The measurements above
were collected with the upstream comparison kernel.

On a Linux build host run `make custom-linux`. On the target OTP host run
`make custom-linux-worker` with the resulting artifact directory to profile
and package the custom kernel. Use `CHECK_WORKER=1` to run the guest boot,
restore and Alpine suites against that package. [Kernel build and maintenance instructions](https://github.com/benoitc/unkernel_beam/tree/kernel/small-linux/kernel/linux)
