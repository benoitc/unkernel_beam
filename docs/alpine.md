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

## Install Python in beam-linux

[![Terminal recording of installing Python in beam-linux and printing 42 after an offline reboot](assets/beam-linux-python.gif)](https://github.com/benoitc/unkernel_beam/releases/download/beam-linux-v0.1.0/beam-linux-python.mp4)

VHS recorded this guest terminal on an Apple Silicon MacBook Pro running
erlang_wasm 0.18.1. The recording skips the package download and boot waits.
[Charmbracelet VHS](https://github.com/charmbracelet/vhs) · [Download the MP4](https://github.com/benoitc/unkernel_beam/releases/download/beam-linux-v0.1.0/beam-linux-python.mp4)

From the repository root, build the worker and fetch the matching Alpine image.

```sh
WASM_NIF=off make beam-linux-worker alpine
```

On the host, change into the directory printed after `beam-linux worker build
directory`. Copy the Alpine image into that stage and start its guest console.

```sh
cp ../../../priv/alpine.erofs priv/
WASM_NIF=off erl -noshell -pa _build/default/lib/*/ebin \
  -s unkernel_beam main distro=alpine net data=python.img
```

Inside Alpine, install Python and run a calculation.

```sh
sudo apk add python3
python3 -c 'print(6 * 7)'
sync
```

Once you see `42` and `sync` returns, press **Ctrl-]**. From the same host
directory, boot again with the same data disk and networking disabled.

```sh
WASM_NIF=off erl -noshell -pa _build/default/lib/*/ebin \
  -s unkernel_beam main distro=alpine data=python.img
```

At the guest prompt, run `python3 --version`. The recorded guest returned
`Python 3.14.10`. A fresh install uses the version in the Alpine repository.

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
