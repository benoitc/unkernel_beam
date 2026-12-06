# Use Alpine

This page shows you how to work in Alpine Linux in the guest. You run its
programs, add packages with `apk`, keep them from one boot to the next and
run them on files from the host. You need it when the base shell's
programs are not enough. Of the two distros, start with Alpine. Its image
is 4 MB against Debian's 78 MB, and it reaches its first program in about
half the time.

## Get the image

```sh
make alpine
```

This fetches `priv/alpine.erofs`, Alpine 3.24 for aarch64, from the
unkernel release that goes with the kernel.

## Boot it and run a program

```erlang
{ok, Vm} = unkernel_beam:boot(#{distro => alpine}),
{ok, #{stdout := <<"3.24.4\n">>}} = unkernel_beam:exec(Vm, "cat", ["/etc/alpine-release"]).
```

From a shell, `make run DISTRO=alpine` gives you its console.

To compare execution speeds with more guest RAM, build the kernel unit once,
then start a 1 GiB guest with the guest-code JIT enabled. Use `JIT=0` for
the interpreter control. The distro default is 512 MiB.

```sh
make unit alpine
make run DISTRO=alpine NET=1 JIT=1 MEMORY_MIB=1024
```

## Add packages

`apk` needs the network, and root:

```erlang
{ok, Vm} = unkernel_beam:boot(#{distro => alpine, net => true, data => "alpine.img"}),
Root = #{user => 0, timeout => timer:minutes(15)},
{ok, #{exit_code := 0}} = unkernel_beam:exec(Vm, "apk", ["add", "jq"], Root).
```

You don't need `apk update` first. The download is quick, but `apk`'s own
work is aarch64 code that the kernel emulates. Adding jq took 2.5 minutes
on an Apple M4 Pro under load, and `exec` gives up after five minutes
unless you pass `timeout`.

Most of that time is the package index, which `apk` reads whole for each
operation: looking one package up offline takes about 21 s on an Apple M5
Pro, and 19 s on [a native guest memory](performance.md#a-native-guest-memory).
So pay it once. Install on a data disk as in [Keep them](#keep-them), or set
a machine up, [save it](snapshots.md), and restore it for each job in under
two seconds.

## Install Python in beam-linux

[![Terminal recording of installing Python in beam-linux and printing 42 after an offline reboot](assets/beam-linux-python.gif)](https://github.com/benoitc/unkernel_beam/releases/download/beam-linux-v0.1.0/beam-linux-python.mp4)

VHS recorded this guest terminal on an Apple Silicon MacBook Pro running
erlang_wasm 0.18.1. The recording skips the package download and boot waits.
[Charmbracelet VHS](https://github.com/charmbracelet/vhs) · [Download the MP4](https://github.com/benoitc/unkernel_beam/releases/download/beam-linux-v0.1.0/beam-linux-python.mp4)

### Create a reusable data image

This recipe creates `python.img` on your host. Alpine boots from the read-only
`alpine.erofs` base. The guest stores installed packages and other changes on
the writable `.img` disk. To prepare another toolchain, choose a different
disk name and change the packages you install.

1. **Prepare the worker on the host.** From the repository root, build the
   worker and fetch Alpine. If you already built the worker, run just
   `make alpine` and reuse its build directory.

   ```sh
   WASM_NIF=off make beam-linux-worker alpine
   ```

2. **Choose where to keep the image.** Change into the directory printed after
   `beam-linux worker build directory`, then run the following in your host
   shell. This keeps the data disk outside the disposable build directory.

   ```sh
   cp ../../../priv/alpine.erofs priv/
   mkdir -p "$HOME/beam-linux-images"
   disk="$HOME/beam-linux-images/python.img"
   WASM_NIF=off erl -noshell -pa _build/default/lib/*/ebin \
     -s unkernel_beam main distro=alpine net "data=$disk"
   ```

   On first boot, the runtime creates the file from its data disk template.
   Give it a new filename to start clean. An existing image at that path is
   reopened with its contents intact.

3. **Install Python inside Alpine.** The first boot enables networking so
   `apk` can fetch packages. At the guest prompt run:

   ```sh
   sudo apk add python3
   python3 -c 'print(6 * 7)'
   sync
   ```

   After you see `42` and `sync` returns to the prompt, press **Ctrl-]** to
   stop the guest and return to the host shell.

4. **Verify the image offline.** From the same host shell and worker directory,
   boot the same Alpine base and data disk. Omit `net` on this boot.

   ```sh
   WASM_NIF=off erl -noshell -pa _build/default/lib/*/ebin \
     -s unkernel_beam main distro=alpine "data=$disk"
   ```

   Run `python3 -c 'print(6 * 7)'` at the guest prompt. Seeing `42` again
   confirms Python persisted on disk. Press **Ctrl-]** to stop the guest.

Keep `python.img` with its matching Alpine base for future boots. To use it
as a template for concurrent jobs, stop the guest first, then make a separate
writable copy per worker and pass each copy's path as `data`. The disk is
sparse, so use a sparse-aware copy tool if allocated host space matters.

To record a fresh run, install VHS 2 and FFmpeg. Set `BEAM_LINUX_STAGE` to the
absolute path of the worker stage containing `priv/alpine.erofs`. From the
repository root, run `vhs scripts/beam-linux-python.tape`. It creates a new
temporary data disk and writes `docs/assets/beam-linux-python.gif` and
`_build/beam-linux-python.mp4`. [VHS tape](https://github.com/benoitc/unkernel_beam/blob/main/scripts/beam-linux-python.tape)

## Keep them

With `data`, the packages go to `alpine.img` on the host. The next boot
has them, and needs no network to run them:

```erlang
{ok, _} = unkernel_beam:exec(Vm, "sync", []),
ok = unkernel_beam:stop(Vm),

{ok, Vm2} = unkernel_beam:boot(#{distro => alpine, data => "alpine.img"}),
{ok, #{stdout := <<"jq-1.8.2\n">>}} = unkernel_beam:exec(Vm2, "jq", ["--version"]).
```

To set a machine up once and boot it many times, install only what is
missing. On a disk that has jq, this runs in seconds:

```erlang
{ok, Vm} = unkernel_beam:boot(#{distro => alpine, net => true, data => "alpine.img"}),
{ok, #{exit_code := 0}} =
    unkernel_beam:exec(Vm, "sh", ["-c", "apk info -e jq || apk add jq"],
                       #{user => 0, timeout => timer:minutes(15)}).
```

`alpine.img` is a sparse file: 4 GiB for the guest, about 5 MB on the host
with jq in it.

## Run them on host files

Mount a host directory, here one holding `order.json`
(`{"id": 7, "items": ["a", "b"]}`), and point the program at it:

```erlang
ok = unkernel_beam:mount(Vm, "/mnt/host", "/srv/orders"),
{ok, #{exit_code := 0}} =
    unkernel_beam:exec(Vm, "sh", ["-c", "jq '.items | length' /mnt/host/order.json > /mnt/host/count.txt"]),
{ok, <<"2\n">>} = file:read_file("/srv/orders/count.txt").
```

[Share files](sharing-files.md) says what the guest can reach there.

## Notes

- Packages are for aarch64, the machine the kernel emulates (`uname -m`).
- Programs run as `user` (uid 1000). Pass `user => 0` to run one as root.
- A machine with a distro gets 512 MiB of memory unless you set
  `memory_mib`. Without a data disk, what you install takes its room from
  that memory, and is gone when the machine stops.
- One data disk serves Alpine and Debian: each keeps its changes in
  `/data/distros/NAME/`.
- [Boot a distro](distros.md) covers images of your own and more disks,
  and [Use the network](network.md) the network.
