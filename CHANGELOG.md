# Changelog

## 0.2.0 - 2026-12-14

### New

- A third backend, `nif`, runs the kernel compiled ahead of time to native
  code by wasm2nif. A machine answers its first command in about 0.14 s
  from a fresh node and a restored one in about 33 ms, it takes a quarter
  to a half of the memory it takes on Wasmtime, and nothing is compiled
  while the node runs: no JIT, no executable memory. Guest programs run 11
  to 17% slower than on Wasmtime. You build it once per kernel and host
  with `make nif` (Linux) and `make nif-freebsd`, which need a C compiler;
  `make kernel-artifact` packs it for hosts without one.
- A snapshot saved on any backend restores on any other.
- The Linux kernel is now Unkernel 0.3.0-261211-8c60aa6, and the FreeBSD
  kernel the build of December 5 (kernel 6fb6d50), which adds sound and
  virtio drivers; the host reports both devices as absent.
- `bench/backends` compares the three backends on boot, restore, a package
  lookup and busy workers.

### Fixed

- The first command after a restore could fail with a reset connection,
  about one restore in four with FreeBSD on Wasmtime: the restored kernel
  dropped the connection the host had just opened. It now keeps it.
- Ctrl-C at the console opened the Erlang node's break menu, and the next
  key typed stopped the node. It now goes to the guest's program, as in
  `npx unkernel`, and the node `make run` starts ignores it.
- Stopping a machine now waits until its kernel has stopped running before
  freeing its memory.
- Fetching a distro image no longer prints compiler warnings.

### Upgrading

- Snapshots saved with the previous kernels do not restore on the new ones.
- After fetching the new kernels, run `make unit` again, and `make nif` and
  `make nif-freebsd` if you use the `nif` backend.

## 0.1.0 - 2026-12-10

First release. unkernel_beam boots a real Linux kernel compiled to
WebAssembly from Erlang, on Erlang/OTP 29, with either erlang_wasm or
Wasmtime.

- It pins Unkernel 0.3.0-261208-e33fa0c (Linux 7.3.8) and erlang_wasm
  0.22.0, with a compiled profile of the kernel for erlang_wasm.
- It boots the bundled base system, or the Alpine and Debian images, and a
  FreeBSD kernel; it runs guest commands, shares host directories, and
  saves and restores machines.
- On Alpine, 32 MiB of compressed swap or a swap file on a data disk can be
  turned on from the kernel command line, and so can guest ASLR.
- The erlang_wasm 0.22.0 unit format changed: run `make unit` (or
  `make native-unit` for a native guest memory) after upgrading.
