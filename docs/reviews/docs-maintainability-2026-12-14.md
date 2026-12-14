# Documentation and maintainability review, 2026-12-14

This is the review that gates the next release. It covers `main` at
`0d3760a`: the `nif` backend (#42), the vsock restore fix (#41), the
console Ctrl-C fix (#44) and the `fetch-distro` warnings (#43). The kernel
update (#45) was still open; it changes pins, hot lists and two `uname`
examples, nothing this review depends on. No source code was changed.

## What it found

- **Good bones.** Every module has a moduledoc, the guides are task-oriented,
  and `docs/how-it-works.md` already has a module map and an "If you want to
  change something" list.
- **Three things that mislead a reader today**, proposed as must-fix before
  the release:
  1. There is no `CHANGELOG.md`. The release rules say release notes reuse
     the CHANGELOG section, and the 0.1.0 notes exist only on GitHub.
  2. `docs/getting-started.md` says the first program waits "about 40
     seconds". With the compiled unit it now answers in 2.0 to 2.9 s from a
     fresh node on the M5 Pro. Its memory figures per machine (450 MB, 1.2 GB
     interpreted) predate several releases and were not re-measured here.
     `README.md`'s "What to expect" was measured on erlang_wasm 0.16.0; the
     project is on 0.22.0.
  3. The module map in `docs/how-it-works.md` leaves out `uk_control`,
     `uk_jit` and `uk_kernel`.
- **Structure.** `README.md` (318 lines) mixes orientation, backend choice,
  deployment, the API, measurements and test commands. `docs/how-it-works.md`
  (377 lines) mixes the architecture with measurement logs that belong in
  `docs/performance.md`.
- **No contributor guide.** The test matrix (`UNKERNEL_BOOT`, `UNKERNEL_DISTRO`,
  `UNKERNEL_FREEBSD`, `UNKERNEL_BACKEND`), the make targets, `scripts/`, the
  benchmarks, the sanitizer runs and the CI jobs are spread over the README,
  `how-it-works`, the bench READMEs and PR descriptions.
- **One module is hard to enter.** `uk_vm` (1,137 lines, 94 functions, 42
  exports; `start/1` is 191 lines, `handle_call/3` 171) holds seven
  responsibilities. It is the only module a contributor cannot understand
  without reading most of it. Adding a backend touches 17 backend branches in
  `uk_vm`, 14 in `uk_backend`, 5 in `uk_kernel` and 3 in `uk_host`, and the
  contract a backend must meet is written down nowhere.

## 1. Recommended documentation structure

A reader goes down this path. Each step links to the next.

| Order | Document | Intent | After reading, you know |
| --- | --- | --- | --- |
| 1 | `README.md` | Orientation | What it is, who it is for, the three backends in one table, how to run it in a minute, where to go next |
| 2 | `docs/getting-started.md` | First machine | How to boot, run a program, share a directory, stop |
| 3 | `docs/concepts.md` (new) | Mental model and vocabulary | Kernel as wasm, host imports, tasks, backends, units, kwtty, vsock, 9p, disks, snapshots, kernel profiles |
| 4 | `docs/how-it-works.md` | Architecture mapped to modules | Which module does what, why it is shaped that way, where its tests are |
| 5 | Task guides | One job each | Programs, vsock, files, distros, Alpine, network, FreeBSD, snapshots, workers |
| 6 | `docs/deployment.md` (new) | Ship a kernel | Kernel artifacts, the beam-linux worker, packing the NIF, versions that must match |
| 7 | `docs/performance.md` | Every measurement | Numbers with their date, versions and host |
| 8 | `CONTRIBUTING.md` (new) | Change it safely | Build, test matrix, CI, sanitizers, benchmarks, kernel bumps, doc style, PR rules |
| 9 | `CHANGELOG.md` (new) | What changed | Per release, in plain words |

## 2. Main starting point

You start at `README.md`, then `docs/getting-started.md`. If you want to
change the code, read `CONTRIBUTING.md`, then the module map and "If you
want to" in `docs/how-it-works.md`.

## 3. Audience and purpose

| Document | Reader | Purpose | Level |
| --- | --- | --- | --- |
| README | Anyone arriving | Decide if it fits, run it once | Overview |
| getting-started | New user | First machine from an Erlang shell | Steps |
| concepts | User or contributor | Vocabulary before the details | Conceptual |
| how-it-works | Contributor | Architecture, design reasons, module map | Design |
| task guides | User | One job each | Steps |
| deployment | Operator | Ship kernels and units to hosts | Steps |
| performance | Operator, contributor | Sizing and trade-offs | Data |
| CONTRIBUTING | Contributor | Workflows, tests, review rules | Steps |
| CHANGELOG | Everyone | Release history | List |

## 4. Each existing document

| Document | Action | Reason |
| --- | --- | --- |
| `README.md` | Rewrite (trim to about 150 lines) | Move "What to expect" to performance, "Build the beam-linux worker" and "Package the upstream Linux kernel" to deployment, "Test it" to CONTRIBUTING. Keep the backend table short and link to performance |
| `docs/getting-started.md` | Keep, fix | Replace the 40 s claim with current numbers and re-measure the memory per machine; move "Keep a Linux kernel for deployment" to deployment |
| `docs/how-it-works.md` | Split | Keep the architecture; move "Boot and execution measurements", the `nif` table and "Guest SIMD" to performance; add the three missing modules to the map; extend "If you want to" |
| `docs/performance.md` | Keep, absorb | Receives the measurements above; each section states its versions (some are at erlang_wasm 0.18) |
| `docs/small-linux-worker.md`, `docs/embedded-linux-worker.md` | Keep, check overlap | Both explain a worker; see question 3 |
| `docs/alpine.md`, `distros.md`, `freebsd.md`, `network.md`, `programs.md`, `sharing-files.md`, `snapshots.md`, `vsock.md` | Keep | Task-oriented and focused |
| `docs/features.md` | Keep | Roadmap, short |
| `kernel/beam-linux/README.md`, `bench/*/README.md` | Keep | Link them from CONTRIBUTING |

## 5. Missing documents

- `CHANGELOG.md`: releases in plain words; 0.1.0 from its GitHub notes.
- `CONTRIBUTING.md`: see section 11.
- `docs/concepts.md` with a glossary: unkernel, kwemu, kwtty, task, park
  cycle, `kw_resume`, backend, fiber, unit, hot list, compiled tier, initrd,
  distro image, data disk, kernel profile, machine option versus host option.
- `docs/deployment.md`: kernel artifacts, the beam-linux worker, the NIF in
  artifacts, which versions must match (OTP, erlang_wasm ABI, architecture).
- A list of `scripts/` and what each one is for (a section in CONTRIBUTING).

## 6. Concepts that need their own explanation

- **Host imports and absent devices**: why the kernel imports 83 functions,
  and why an unknown `unkernel` import answers `-ENODEV` or 0.
- **The task model**: `wasm_switch_to`, a task as a process on `wasm` and as
  a fiber on `wasmtime` and `nif`, and why snapshots never contain either.
- **Backends**: what each one trades, and what a backend must provide.
- **Units and hot lists**: why `wasm` compiles only part of the kernel, how
  `make hot` chooses, and the sampling limitation found on 2026-12-14.
- **Kernel profiles**: what differs between Linux and FreeBSD (custom
  sections, root, data disk, no 9p).
- **Snapshots**: the park cycle, what the file holds, why disks must be
  unchanged, and which vsock connections survive a restore.
- **The console**: its four modes and which keys go where.

## 7. Navigation guide

| Concept | Module | Tests | Read first |
| --- | --- | --- | --- |
| Public API | `unkernel_beam` | `uk_boot_SUITE` | getting-started |
| One machine | `uk_vm` | `uk_boot_SUITE`, `uk_restore_SUITE` | how-it-works |
| Backend choice | `uk_backend`, `uk_wasm2nif` | `uk_backend_SUITE` | how-it-works, performance |
| Kernel imports | `uk_host` | `uk_boot_SUITE`, `uk_vsock_keep_SUITE` | how-it-works |
| Kept kernels | `uk_kernel` | `uk_boot_SUITE` (prewarm) | snapshots |
| Console | `uk_console` | `uk_console_SUITE` | getting-started |
| vsock | `uk_vsock` | `uk_vsock_SUITE`, `uk_vsock_keep_SUITE` | vsock |
| Programs | `uk_tty` | `uk_vsock_SUITE`, `uk_boot_SUITE` | programs |
| Shared files | `uk_9p` | `uk_9p_SUITE` | sharing-files |
| Disks | `uk_block` | `uk_block_SUITE`, `uk_distro_SUITE` | distros |
| Network | `uk_net`, `uk_net_tcp`, `uk_net_pkt` | `uk_net_SUITE` | network |
| Snapshots | `uk_snapshot`, `uk_vm` | `uk_snapshot_SUITE`, `uk_restore_SUITE` | snapshots |
| Guest JIT | `uk_jit` | `uk_jit_SUITE` | (missing) |
| Worker control | `uk_control` | `uk_control_SUITE` | embedded-linux-worker |

## 8. Modules that need better documentation

- **`uk_vm`**: say in its moduledoc which of its seven parts lives where
  (section 9), and which are backend-specific.
- **`uk_backend`**: the backend contract is implicit, spread over
  `uk_backend`, `uk_vm`, `uk_host` and `uk_kernel`. Write it down (section 11).
- **`uk_jit`**: no guide; explain that it exists only on `wasm`, and how it
  relates to kwemu's JIT and to `jit => true`.
- **`uk_control`**: its wire format lives in the embedded worker guide; the
  module should link there. It is missing from the ex_doc groups too.
- **`uk_kernel`**: what a holder keeps on each backend.

## 9. Size and complexity

| Module | Lines | Functions | Exports | Longest functions (lines) |
| --- | ---: | ---: | ---: | --- |
| `uk_vm` | 1,137 | 94 | 42 | `start/1` 191, `handle_call/3` 171, `dispatch_fiber/5` 49 |
| `uk_9p` | 963 | 71 | 13 | `op/3` 163, `handle_call/3` 68, `handle/3` 49 |
| `uk_vsock` | 733 | 61 | 23 | `handle_call/3` 58, `receive_pkt/4` 46 |
| `uk_host` | 601 | 40 | 1 | `host/4` 128, `wasi/2` 78 |
| `unkernel_beam` | 486 | 35 | 28 | `cli_opt/1` 25 |
| `uk_tty` | 445 | 35 | 13 | `read_opened/3` 30 |
| `uk_net` | 411 | 30 | 8 | `handle_info/2` 50 |
| others | 94 to 364 | | | none over 37 lines |

- **`uk_vm`**: primary problem **module organisation**. Seven
  responsibilities: building the instance per backend; running tasks
  (processes on `wasm`, a fiber runner otherwise); the guest's input queues
  (stdin, initrd files, vsock and network frames); snapshot orchestration;
  restoring memory; normalising machine options; and the banner. `start/1`
  reads as one long setup sequence. Documentation should name these parts
  first. A later split could move machine options, restore and the runners
  into their own modules; it would touch `uk_boot_SUITE`, `uk_restore_SUITE`
  and `uk_backend_SUITE`. See question 6.
- **`uk_9p`**: **documentation**. `op/3` is one clause per 9P message, a
  coherent dispatch table. A table of supported messages and of the path
  safety rule (`host/2`) would help more than a split.
- **`uk_host`**: **documentation**. `host/4` is one clause per import; a
  table from import to module would make it navigable.
- **`uk_vsock`**: **architecture**. A protocol state machine whose size
  matches its job.

## 10. Functions worth a second look

`uk_vm:start/1` (191 lines) and `uk_vm:handle_call/3` (171) are the only
ones where size hides intent. The long dispatch functions (`uk_9p:op/3`,
`uk_host:host/4`, `uk_host:wasi/2`) are long because the protocols are wide;
leave them.

## 11. Contributor workflows ("If you want to...")

For `CONTRIBUTING.md` and the end of `how-it-works`:

- **Add a backend**: `uk_backend` (`normalize/1`, `default/0`, `load/2`,
  `inspect/2`, `claims/2`, `destroy/2`, `module/1`); in `uk_vm`, `start/1`
  (memory, instantiate, runner, context) and the banner; `uk_host`'s
  `backend/0` (block or suspend); `uk_kernel:prewarm/2`;
  `unkernel_beam:cli_opt/1`. Check with `uk_backend_SUITE` and every boot
  suite under `UNKERNEL_BACKEND`.
- **Answer a new kernel import or device**: `uk_host:host/4` and `absent/1`;
  read the kernel's driver to see what "absent" means there. Check with
  `uk_boot_SUITE` and `uk_freebsd_SUITE`.
- **Bump a kernel**: Makefile pins, the fetch scripts, an imports diff, `make
  hot` (and its Linux sampling limitation), `make unit`, `make nif`, the
  `uname` examples, every boot suite. Snapshots of the old kernel stop
  restoring.
- **Change what a snapshot holds**: as listed in `how-it-works` today.
- **Change the console**: `uk_console`; check by hand with `make run`, or in
  a pseudo-terminal as done for #44.
- **Follow a command through the system**: `unkernel_beam:exec/4`, then
  `uk_tty`, `uk_vsock`, the queues in `uk_vm`, the vsock imports in `uk_host`.
  Tracing those packets is how #41 was found.
- **Extend the public API**: `unkernel_beam`, its docs, the ex_doc groups.
- **Measure**: `bench/backends`, `bench/apk-search`, `bench/crypto`; a quiet
  host and fresh nodes.

## 12. Diagrams and examples

- One architecture diagram: a node, one `uk_vm` per machine, its tasks or
  runner, the imports in `uk_host`, the device processes (console, vsock,
  9p, block, network), and the three backends under them.
- One sequence: `exec/4` through kwtty and vsock.
- One sequence: a snapshot's park cycle, and a restore with the vsock
  connections it keeps.

## 13. Questions for the maintainer

1. Start a `CHANGELOG.md` now, with 0.1.0 from its GitHub notes and the next
   release on top?
2. Should the README keep any measurements, or only link to performance?
3. Do `small-linux-worker` and `embedded-linux-worker` serve different
   readers, or should they merge?
4. Is `uk_control` public API? It is missing from the ex_doc groups.
5. Should the backend contract become explicit (a behaviour or a documented
   list) before a fourth backend?
6. Split `uk_vm` now, after this release, or not at all?
7. For Linux hot lists: keep carrying the profile by name at each bump, or
   fix the sampling first?
8. Should the measurements on the `review/execution-architecture` branch
   land somewhere?

## 14. Implementation order

Proposed for before the release:

1. `CHANGELOG.md` with 0.1.0 and the new release.
2. Fix the getting-started boot time (40 s), re-measure its memory per
   machine, and date the README's "What to expect", or move it.
3. Add `uk_control`, `uk_jit` and `uk_kernel` to the module map.

After the release:

4. `CONTRIBUTING.md` with the test matrix, scripts and workflows.
5. Move measurements from README and `how-it-works` into performance.
6. `docs/concepts.md` with the glossary.
7. `docs/deployment.md`.
8. The backend contract; then decide about `uk_vm`.
9. The three diagrams.

## Update for 0.3.0, main at `1ff67df`

Since `0d3760a`: the kernel update (#45), 0.2.0 (#46), the web shell example
(#47, #48, #50), the website on the `nif` backend (#49), a prebuilt build
attached to each release (#51) and erlang_wasm 0.25.0 (#53). No module in
`src/` changed apart from the version, so sections 8 to 10 stand as written.

**Done.** The three must-fix items went into 0.2.0: `CHANGELOG.md`, the
getting-started numbers, and the module map with `uk_control`, `uk_jit` and
`uk_kernel`.

**New since the review.**

- `docs/web-shell.md` follows the guide template and is in the ex_doc
  extras. `examples/` is not mentioned in `docs/how-it-works.md`; a line
  saying it holds runnable examples, built only in the `examples` profile,
  is enough.
- How you get the kernel's compiled code changed twice. A release now
  carries a prebuilt build per platform, which `make fetch` installs. And
  since erlang_wasm 0.25.0 a unit loads on any machine with the same OTP
  release; only the NIF is per platform. Two sections still say to build
  on the target platform: "Package the upstream Linux kernel for
  deployment" in `README.md` and "Keep a Linux kernel for deployment" in
  `docs/getting-started.md`.
- The release process now has moving parts that are written down only in
  workflow comments: tagging `v<vsn>` runs `.github/workflows/release.yml`,
  which builds, boots and attaches the builds and creates the release from
  the CHANGELOG section if it is missing; `workflow_dispatch` rebuilds for
  an existing tag; `PREBUILT=0` turns the fetch off, as CI does. This
  belongs in the CONTRIBUTING guide proposed in section 11.

**Still open.** Questions 2 to 8 in section 13 have no answer yet.
`README.md`'s "What to expect" is still measured on erlang_wasm 0.16.0.

**Proposed before 0.3.0.**

1. Both deployment sections: say a release carries the archive per
   platform, that the unit inside fits any machine with the same OTP
   release, and that `make kernel-artifact` is for a kernel or OTP the
   release was not built for.
2. CHANGELOG: turn Unreleased into 0.3.0. The unit format change is
   breaking, so a minor version.

**After 0.3.0.** Everything in section 14 from step 4, with the release
process added to CONTRIBUTING, and the `examples/` line in how-it-works.
