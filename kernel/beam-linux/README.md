# beam-linux

This directory maintains a headless Linux kernel for Erlang-hosted command-line
workers. Linux runs as a Wasm module. Its kwemu engine runs AArch64 application
binaries. The guest identifies its kernel with the `-beam-linux` release
suffix.

We maintain the Linux configuration as [a patch](https://github.com/benoitc/unkernel_beam/blob/main/kernel/beam-linux/0001-headless-worker.patch)
over the pinned port's `arch/wasm/configs/kw_defconfig`. The build appends our
patch to the port's Linux patch series before running Kbuild. This gives
reviewers a short list of the decisions we own, and produces a resolved
`linux.config` for inspecting all the effective settings. [Source pins and build recipe](https://github.com/benoitc/unkernel_beam/blob/main/kernel/beam-linux/build.sh)

The worker has one CPU and retains kwemu JIT capability, HVC console, PTYs,
vsock, IPv4, 9P, EROFS and writable ext4 block storage. Its configuration
disables Bluetooth, USB, framebuffer, DRM, audio, media devices and desktop
input. The bundle includes a release initramfs and the data-disk template.
It omits the SMP conversion patch and the Vulkan and VA-API guest libraries.

## Use the checked-in kernel

[beam-linux.tar.gz](https://github.com/benoitc/unkernel_beam/blob/main/kernel/beam-linux/beam-linux.tar.gz) contains our compiled portable
Wasm, resolved Linux configuration, the applied patch, notices, build
metadata and checksums. The Wasm is 8,658,288 bytes with SHA-256
`0e9afae29621f11a0b1f1d060d70f659c6d5ab3b5a3f11e445325c9da98ca92f`.
CI rebuilds it from source and compares the Wasm and configuration before
qualifying a release. The compiled OTP unit is generated on each target.

```sh
WASM_NIF=off make beam-linux-worker
```

To run Python in the worker and keep it across reboots, follow the
[Alpine walkthrough and demo](../../docs/alpine.md#install-python-in-beam-linux).

## Build the portable kernel

The reference build uses Ubuntu 24.04 with clang/LLVM and lld 22.1.8, Zig 0.16.0, Node 26, Git, CMake, Ninja,
a host C/C++ toolchain, make, flex, bison, bc, m4, e2fsprogs, Python 3 and
the usual Unix archive and patch tools. CI records the runner setup. Allow
space and time for a first build of the patched Wasm linker and Linux source.
Set `JOBS` to limit parallel compiler jobs. The recipe uses the pinned
port commit date for the linker patches so the embedded LLD revision also
reproduces when the compiler cache is empty.

```sh
make beam-linux
cd _build/beam-linux/artifacts
sha256sum -c SHA256SUMS
```

The output contains `unkernel.wasm`, the resolved Linux configuration, the
applied patch, source revisions, notices and checksums. The source and object
trees live under `_build/beam-linux/`. A repeat build reuses them. The
**beam-linux** Actions workflow also builds the portable artifact when the
recipe changes. Download the `beam-linux-<commit>` artifact to use it on
another host without installing a Linux compiler there.

The initramfs uses the checked-in Alpine AArch64 `busybox-static-1.37.0-r31.apk`
(GPL-2.0-only). Alpine mirrors retire old revisions. The build verifies our
copy against the port's SHA-256 pin before staging it. When updating the port,
update the APK alongside its pin. [Alpine BusyBox source and packaging recipe](https://gitlab.alpinelinux.org/alpine/aports/-/tree/c3ef5d10e6ef6528852c51f0564963e2f8c1be19/main/busybox)

## Prepare a worker for a target host

Use OTP 29 and rebar3 on the deployment platform. To package a fresh source
build or a downloaded CI candidate, pass its directory to the target:

```sh
WASM_NIF=off make beam-linux-worker BEAM_LINUX_DIR=/path/to/artifacts
```

This verifies the files, builds a separate application stage and compiles the
functions listed in [the worker profile](https://github.com/benoitc/unkernel_beam/blob/main/kernel/beam-linux/worker-hot-names.txt). It resolves
their names to indexes in the selected kernel. A missing name fails the
build so a kernel upgrade cannot silently discard workload coverage. It prints the
stage directory and writes the deployment archive to
`_build/beam-linux/beam-linux-worker.tar.gz`. Install the archive's `priv/` files into
the application's `priv/` at release assembly time. In the printed stage the
normal `unkernel_beam:boot/1` and restore paths already use the beam-linux kernel.
The upstream comparison build remains available through `make kernel-artifact`.

Set `CHECK_WORKER=1` on the same make command to fetch the pinned Alpine
disk and run the project's real boot, restore and distro suites against the
beam-linux stage. These exercise command execution, terminal access, vsock,
networking, 9P, persistent storage and snapshots. Qualify each kernel revision
with a fresh snapshot, since restore checks the kernel content hash.

A maintainer can tag a tested revision with `beam-linux-v*` for distribution.
The workflow builds and qualifies that revision before publishing the Wasm,
source metadata and Linux x64 OTP 29 worker on a named GitHub release. Ordinary
branch builds produce CI artifacts.

## Maintaining the profile

The profile is 347 function names: the 329 of the measured upstream
worker's hot list, and 18 emulator functions a package lookup ran
interpreted, added once they were measured to pay
([lookup benchmark](https://github.com/benoitc/unkernel_beam/blob/main/bench/apk-search/README.md#the-18-functions-the-lookup-runs-interpreted)). A profile sampled solely during 20 boots of this
headless kernel picked 69 functions on the Mac mini and took 23 minutes to
build and test zlib. Resolving the workload profile by name brought that
same job back below 90 seconds. When the port or compiler renames a function,
inspect the new name section, update the profile and repeat a verified build.

Update the pinned port in `build.sh` and rebase our config patch when taking a
new Linux version. Build and inspect the resolved config, then run the worker
suites and a representative compile/test job. Compare the portable byte count,
time to a first verified command, peak host RSS and concurrent build rate on
the same host. The baseline uses the upstream kernel with 64 MiB of guest
RAM. Its published measurements do not measure this build. [Worker sizing](../../docs/performance.md)

To promote new portable bytes, download the source-build job's artifact,
verify its `SHA256SUMS`, then tar its contents into `beam-linux.tar.gz`
and update the digest and byte count above. The source-build job uploads the
candidate before comparing it with the checked-in kernel, so a change can be
qualified and reviewed in the same PR.
