# The unkernel_beam Linux kernel

This directory maintains a headless Linux kernel for Erlang-hosted command-line
workers. Linux runs as a Wasm module. Its kwemu engine runs AArch64 application
binaries. The guest identifies its kernel with the `-unkernel-beam` release
suffix.

We maintain the Linux configuration as [a patch](0001-headless-worker.patch)
over the pinned port's `arch/wasm/configs/kw_defconfig`. The build appends our
patch to the port's Linux patch series before running Kbuild. This gives
reviewers a short list of the decisions we own, and produces a resolved
`linux.config` for inspecting all the effective settings. [Source pins and build recipe](build.sh)

The worker has one CPU and retains kwemu JIT capability, HVC console, PTYs,
vsock, IPv4, 9P, EROFS and writable ext4 block storage. Its configuration
disables Bluetooth, USB, framebuffer, DRM, audio, media devices and desktop
input. The bundle includes a release initramfs and the data-disk template.
It omits the SMP conversion patch and the Vulkan and VA-API guest libraries.

## Build the portable kernel

Use Linux with clang/LLVM and lld 22, Zig 0.16.0, Node 26, Git, CMake, Ninja,
a host C/C++ toolchain, make, flex, bison, bc, m4, e2fsprogs, Python 3 and
the usual Unix archive and patch tools. CI records the runner setup. Allow
space and time for a first build of the patched Wasm linker and Linux source.
Set `JOBS` to limit parallel compiler jobs.

```sh
make custom-linux
cd _build/custom-linux/artifacts
sha256sum -c SHA256SUMS
```

The output contains `unkernel.wasm`, the resolved Linux configuration, the
applied patch, source revisions, notices and checksums. The source and object
trees live under `_build/custom-linux/`. A repeat build reuses them. The
**Custom Linux** Actions workflow also builds the portable artifact when the
recipe changes. Download the `custom-linux-<commit>` artifact to use it on
another host without installing a Linux compiler there.

## Prepare a worker for a target host

Use OTP 29 and rebar3 on the deployment platform. Put the portable artifact
in `_build/custom-linux/artifacts/`, or pass the directory that contains
`SHA256SUMS` to the target:

```sh
WASM_NIF=off make custom-linux-worker CUSTOM_LINUX_DIR=/path/to/artifacts
```

This verifies the files, builds a separate application stage, profiles the new
kernel's own function indexes and produces its optimized unit. It prints the
stage directory and writes the deployment archive to
`_build/custom-linux/worker.tar.gz`. Install the archive's `priv/` files into
the application's `priv/` at release assembly time. In the printed stage the
normal `unkernel_beam:boot/1` and restore paths already use the custom kernel.
The upstream comparison build remains available through `make kernel-artifact`.

Set `CHECK_WORKER=1` on the same make command to fetch the pinned Alpine
disk and run the project's real boot, restore and distro suites against the
custom stage. These exercise command execution, terminal access, vsock,
networking, 9P, persistent storage and snapshots. Qualify each kernel revision
with a fresh snapshot, since restore checks the kernel content hash.

A maintainer can tag a tested revision with `custom-linux-v*` for distribution.
The workflow builds and qualifies that revision before publishing the Wasm,
source metadata and Linux x64 OTP 29 worker on a named GitHub release. Ordinary
branch builds produce CI artifacts.

## Maintaining the profile

Update the pinned port in `build.sh` and rebase our config patch when taking a
new Linux version. Build and inspect the resolved config, then run the worker
suites and a representative compile/test job. Compare the portable byte count,
time to a first verified command, peak host RSS and concurrent build rate on
the same host. The baseline uses the upstream kernel with 64 MiB of guest
RAM. Its published measurements do not measure this build. [Worker sizing](../../docs/performance.md)
