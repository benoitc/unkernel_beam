# Use beam-linux as an embedded Linux worker

An Erlang application can boot a beam-linux guest, give it a job, collect the
result and stop it. `beam-linux` supplies the headless Linux kernel and a small
boot filesystem with a shell. `unkernel_beam` runs the kernel on the BEAM and
returns a handle for each machine. Guest programs use the AArch64 Linux ABI,
including on an AMD64 host. A dynamically linked program also needs its loader
and libraries in the guest.

## Boot a worker and run one job

From the repository root, build the worker once for your OTP platform.

```sh
WASM_NIF=off make beam-linux-worker
```

Change into the directory printed after `beam-linux worker build directory`.
Start the Erlang shell **from that directory** to pick up the custom kernel and
its compiled unit. Reuse this directory on subsequent runs.

```sh
WASM_NIF=off erl -pa _build/default/lib/*/ebin
```

In the Erlang shell, boot a guest and send it a script over stdin.

```erlang
{ok, Vm} = unkernel_beam:boot(#{memory_mib => 64, net => false}).
{ok, #{exit_code := 0, stdout := Release}} =
    unkernel_beam:exec(Vm, "sh", ["-s"], #{input => <<"uname -r\n">>}).
binary:match(Release, <<"-beam-linux">>).
```

A match returns the offset and length of the kernel suffix. The first
`exec` waits for the guest's built-in terminal service, `kwtty`, to become
ready. A job runner can inspect `exit_code`, `stdout` and `stderr` after
each command. Keep `Vm` for the next example, or call `unkernel_beam:stop(Vm)`.

## Give the guest an agent that stays running

For CI or a host-side coding agent, `exec` may be all you need. The host can
keep the model connection and credentials and send build or test commands to
the guest. If a program needs to keep state across requests, start it once
with `spawn` and talk to it over pipes.

For a working example, create a directory named `agent-files` in the worker
build directory on the **host**. Save the following as `agent-files/agent.sh`.
It numbers each request so you can see that the same process handled both.

```sh
count=0
while IFS= read -r request; do
    count=$((count + 1))
    printf '%s %s\n' "$count" "$request"
done
```

Back in the same Erlang shell, share just that directory read-only and start
the script inside the guest.

```erlang
ok = unkernel_beam:mount(Vm, "/mnt/agent", filename:absname("agent-files"),
                         #{read_only => true}).
{ok, Agent} = unkernel_beam:spawn(Vm, "sh", ["/mnt/agent/agent.sh"],
                                  #{pty => false}).
ok = uk_tty:write(Agent, <<"first\n">>).
ok = uk_tty:write(Agent, <<"second\n">>).
ok = uk_tty:eof(Agent).
```

The calling Erlang process receives `{unkernel_tty, Agent, {stdout, Bytes}}`
messages followed by `{unkernel_tty, Agent, {exit, 0}}`. Together the stdout
chunks contain `1 first\n2 second\n`. Use `flush().` in the Erlang shell to
inspect the messages once the script exits. In an application, receive the
messages until exit and handle stderr, signals and session errors. Keep stdin
open while the agent should accept more requests. When the job is done, stop
the machine.

```erlang
ok = unkernel_beam:stop(Vm).
```

## Run a worker from a prepared Python image

Follow [Create a reusable data image](alpine.md#create-a-reusable-data-image)
to create `$HOME/beam-linux-images/python.img`, install Python and verify it
survives an offline reboot. Stop the console guest before attaching that disk
again. Then, in an Erlang shell started from the worker directory containing
`priv/alpine.erofs`, run Python with guest networking disabled.

```erlang
Disk = filename:join([os:getenv("HOME"), "beam-linux-images", "python.img"]).
{ok, PyVm} = unkernel_beam:boot(#{distro => alpine, data => Disk, net => false}).
{ok, #{exit_code := 0, stdout := <<"42\n">>}} =
    unkernel_beam:exec(PyVm, "python3", ["-c", "print(6 * 7)"]).
ok = unkernel_beam:stop(PyVm).
```

For a long-running Python agent, mount the script directory as in the
previous example and spawn `"python3"` with `["-u", "/mnt/agent/agent.py"]`
before stopping the guest. The current control socket boots the bundled base
filesystem. Use the Erlang API or guest console to attach a prepared image.

## When do you need a socket?

| Caller and purpose | Interface |
| --- | --- |
| Erlang application managing a machine | Call `boot/1`, `snapshot/2` and `stop/1` directly. |
| Host sending a guest program commands | Use `exec/4` or `spawn/4`. Both already use virtio-vsock to reach `kwtty`. |
| Host talking to an existing guest HTTP or TCP service | Start the service on guest loopback and call `unkernel_beam:connect(Vm, Port)`. The proxy works with `net => false`. |
| External process managing machines by ID | Start `uk_control` and send JSON requests over its local Unix-domain socket, as shown below. |

Firecracker's API socket lets an external process configure and start the
VMM. Its vsock device carries application traffic across the guest boundary.
Here, an embedded caller already has both lifecycle calls and a channel to
guest programs. Neither requires SSH or an IP address. This worker runs in
the host Erlang runtime and shares its failure domain. Workloads requiring a
hardware-enforced VM boundary need a virtualization backend.
[Firecracker API example](https://github.com/firecracker-microvm/firecracker/blob/main/docs/getting-started.md#starting-firecracker) · [Firecracker vsock](https://github.com/firecracker-microvm/firecracker/blob/main/docs/vsock.md) · [unkernel_beam vsock](vsock.md)

## Drive a worker from Python over the control socket

Start the controller in an Erlang application or shell built from this checkout.
If you are using an older beam-linux worker directory, build a fresh stage
with `make beam-linux-worker` first. From the new stage, create a private
socket directory on the host and start Erlang.

```sh
export UK_CONTROL_DIR="$(mktemp -d /tmp/uk-control.XXXXXXXX)"
echo "$UK_CONTROL_DIR/control.sock"
WASM_NIF=off erl -pa _build/default/lib/*/ebin
```

```erlang
{ok, Controller} = uk_control:start_link(
    filename:join(os:getenv("UK_CONTROL_DIR"), "control.sock")).
```

In a second terminal, save this as `worker.py` and run
`python3 worker.py /path/printed/above/control.sock` with the actual socket
path. It boots a 64 MiB Linux guest, sends a shell script over stdin, prints
the kernel release and stops the guest.

```python
import base64
import json
import socket
import sys

def request(op, **fields):
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as conn:
        conn.connect(sys.argv[1])
        conn.sendall(json.dumps({"op": op, **fields}).encode() + b"\n")
        with conn.makefile("rb") as stream:
            reply = json.loads(stream.readline())
    if "error" in reply:
        raise RuntimeError(reply["error"])
    return reply

request("boot", id="ci-1", memory_mib=64)
try:
    job = request("exec", id="ci-1", file="sh", args=["-s"], input="uname -r\n")
    sys.stdout.buffer.write(base64.b64decode(job["stdout_b64"]))
    sys.stderr.buffer.write(base64.b64decode(job["stderr_b64"]))
    if job["exit_code"] != 0:
        raise SystemExit(job["exit_code"] or 1)
finally:
    request("stop", id="ci-1")
```

Open one connection per request. Send one UTF-8 JSON object followed by a
newline, up to 64 KiB including the newline. Read one JSON line in reply.

| `op` | Request fields | Success reply |
| --- | --- | --- |
| `boot` | `id`, optional `memory_mib` (32–2048, default 64) | `{"id":"ci-1"}` once the kernel starts. The first command waits for kwtty. |
| `list` | None | `{"machines":["ci-1"]}` lists machines owned by this controller. |
| `exec` | `id`, guest executable `file`, optional string array `args` and UTF-8 string `input` | `stdout_b64`, `stderr_b64`, `exit_code`, `signal`. Output is limited to 1 MiB per stream. |
| `stop` | `id` | `{"id":"ci-1"}` after the guest stops. A separate connection can stop a guest with a running command. |

Failures carry an `error` field, for example `already_exists`, `not_found`
or `output_limit`. A program's nonzero exit is a successful `exec` reply
with its exit status. IDs are local to the controller and survive client
disconnects. A client that loses a boot reply can use `list` to reconcile it.

Keep the socket in a directory you own with mode `0700`. Anyone with access
can execute commands in every machine owned by that controller and allocate
guest memory. Give the socket only to trusted host clients. Socket-created
guests boot the bundled Linux filesystem with guest networking disabled.
Mounts, distro images, snapshots and streaming sessions use the Erlang API.
Calling `uk_control:stop(Controller)` closes the socket and stops its guests.
After a host crash, use a fresh private directory when restarting.
