# Changelog

## Unreleased

### Changed

- erlang_wasm 0.26.0. Nothing changes for you by default, and the
  kernel's compiled code from 0.3.0 keeps working. It adds a setting for
  how many compiled modules a node keeps, which matters when several
  machines run the guest JIT in one node: with the default of 256 they run
  out, and four such machines ran 1.8 times slower than with the JIT off.
  "The guest JIT on several machines" in the performance guide says how to
  raise it.

## 0.3.0 - 2026-12-15

### New

- An example opens a shell on a guest machine in a web browser. Each
  browser tab gets a shell of its own, which starts with a line saying
  which version, backend and kernel it runs on. It listens on this
  computer only, on port 8722 unless you choose another, and can require a
  token. Start it with `make web-shell`, adding `DATA=file` to keep what
  you install between starts, or from Erlang in the new
  `examples` profile, which brings in the Livery web server only for
  examples. See "Open a guest shell in a web browser" in the docs.
- Each release now carries a prebuilt build of the Linux kernel for Linux
  x86-64, Linux arm64 and macOS on Apple silicon, with OTP 29: its
  compiled code and its NIF. On those hosts `make fetch` installs it, so
  you no longer wait minutes for `make unit` or need a C compiler for the
  `nif` backend. It is used only when it matches your kernel, erlang_wasm
  and OTP, and never replaces what you built yourself. `make fetch
  PREBUILT=0` fetches the kernel only.

### Changed

- erlang_wasm 0.25.0. The kernel's compiled code now builds in about two
  minutes with 3.5 GB of memory, for both kernels, where it took several
  minutes and 7 to 9 GB. It also loads on any machine with the same OTP
  release, so a release's prebuilt build works on every Mac, not only the
  one it was built on. Programs in the guest run 2 to 4% slower on it.

### Upgrading

- The format of compiled code changed: run `make unit` again, and
  `make native-unit` if you use it. Until then the kernel boots
  interpreted.

## 0.2.0 - 2026-12-14

### New

- A third way to run the kernel, the `nif` backend: wasm2nif turns the
  kernel into native machine code once, when you build it. A machine then
  answers its first command in about 0.14 s, a restored machine in about
  33 ms, and it uses a quarter to a half of the memory it uses with
  Wasmtime. No code is generated while it runs, which some locked-down
  hosts require. Programs inside the guest run 11 to 17% slower than with
  Wasmtime. You build it once per kernel with `make nif` (Linux) and
  `make nif-freebsd`, which need a C compiler; `make kernel-artifact`
  includes it for hosts that have none.
- A snapshot saved with any backend can be restored with any other.
- The Linux kernel is now Unkernel 0.3.0-261211-8c60aa6, and the FreeBSD
  kernel the build of December 5 (kernel 6fb6d50). The new FreeBSD kernel
  has drivers for sound and for virtio devices; the host tells it that
  neither device is present.
- A new benchmark, `bench/backends`, compares the three backends on start
  time, restore time, a package search and many busy machines.

### Fixed

- The first command after restoring a snapshot could fail with a reset
  connection, about once in four restores with FreeBSD on Wasmtime: the
  restored kernel closed the connection the host had just opened. It now
  keeps it.
- Pressing Ctrl-C in the console opened Erlang's emergency menu, and the
  next key stopped the whole node. Ctrl-C now reaches the program running
  in the guest, as with `npx unkernel`, and can no longer stop the node
  that `make run` starts.
- Stopping a machine now waits for its kernel to finish before releasing
  the machine's memory.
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
