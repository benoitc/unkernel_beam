# Open a guest shell in a web browser

This example gives you a terminal on a guest machine in a web page. A small
web server, built with [Livery](https://github.com/benoitc/livery), serves
the page and connects it to the machine over a WebSocket. Use it to give
people a shell on a machine without installing anything on their side, or
as a starting point for your own web interface. Each browser tab gets a
shell of its own, as separate SSH logins would.

<video controls muted playsinline preload="none" width="100%" poster="assets/web-shell-poster.jpg" src="assets/unkernel-web-shell.mp4" aria-label="An Erlang shell starts the web shell on the nif backend; the browser beside it installs Python in Alpine and runs it"></video>

The recording plays at real speed: `rebar3 as examples shell` on the left,
the page at <http://127.0.0.1:8722/> on the right.

## Start it

The quickest way is the make target, which fetches what it needs and
serves until you press Ctrl-C:

```sh
make web-shell                              # http://127.0.0.1:8722/
make web-shell PORT=9000 BACKEND=nif        # another port, another backend
make web-shell DISTRO=alpine NET=1          # Alpine, with a network
make web-shell DISTRO=alpine NET=1 DATA=python.img   # keep what you install
```

With `DATA`, what you install or write in the guest is kept in that file,
and is there again the next time you start with the same `DATA`. The file
is made the first time.

From an Erlang shell instead: the example lives in its own rebar3 profile,
`examples`, so Livery is only fetched when you use it:

```sh
rebar3 as examples shell
```

```erlang
1> {ok, Shell} = uk_web_shell:start().
```

Open <http://127.0.0.1:8722/>. The first shell waits for the machine to
boot. Before its prompt, the page shows what you are connected to:

```text
unkernel_beam 0.3.0, nif backend
Linux unkernel 7.3.8+ #bdb9ff8723eb Tue Dec  8 09:12:39 UTC 2026 aarch64 Linux
```

Type as in any terminal; `exit` ends the shell and closes the page's
connection.

## Choose the machine

`start/1` boots a machine with the options you give in `machine`, the same
options `unkernel_beam:boot/1` takes:

```erlang
{ok, Shell} = uk_web_shell:start(#{machine => #{backend => nif}}).
{ok, Shell} = uk_web_shell:start(#{machine => #{distro => alpine, net => true}}).
```

To serve a machine you already run, give it as `vm`; stopping the web shell
then leaves it running:

```erlang
{ok, Vm} = unkernel_beam:boot(#{backend => nif}),
{ok, Shell} = uk_web_shell:start(#{vm => Vm, port => 9000}).
```

## Choose the port

The server listens on port 8722 unless you say otherwise. In order, it
takes:

1. the `port` option: `uk_web_shell:start(#{port => 9000})`;
2. the `UK_WEB_SHELL_PORT` environment variable:
   `UK_WEB_SHELL_PORT=9000 rebar3 as examples shell`;
3. 8722.

`make web-shell PORT=9000` sets the first. If the port is taken, `start/1`
answers `{error, ...}` with `eaddrinuse` in it: pick another.

## Let another computer connect

By default the server answers only this computer (`127.0.0.1`). To open it
to others, listen on another address and require a token, which the page's
address must then carry:

```erlang
{ok, Shell} = uk_web_shell:start(#{ip => {0, 0, 0, 0}, token => <<"a-long-random-secret">>}).
%% open http://this-host:8722/?token=a-long-random-secret
```

The token only keeps out people who do not know it. The connection itself
is not encrypted: put the server behind a proxy that adds HTTPS before you
use it across a network you do not trust.

## Stop it

```erlang
ok = uk_web_shell:stop(Shell).
```

This stops the server, and the machine too when `start/1` booted it.

## How it works

- `/` is a page with a terminal drawn by [xterm.js](https://xtermjs.org/),
  loaded from a CDN.
- `/shell` is the WebSocket. When a tab connects, the server opens a shell
  in the guest for it (`unkernel_beam:spawn/4`), the same way `spawn/1`
  does from Erlang.
- What you type goes to the guest as binary messages, and what the guest
  prints comes back the same way. When the window changes size, the page
  sends `{"resize": [Cols, Rows]}` as a text message, and the guest's
  terminal follows.
- Before the shell starts, the server asks the guest for `uname -a` and
  sends it, with unkernel_beam's version and the backend, as the first
  lines of the terminal.
- Closing the tab ends its shell. A shell that ends (`exit`) closes its
  connection.
- A web page cannot send pings itself, so the server sends one to each
  tab every 20 seconds and the browser answers it. That keeps a tab where
  nobody types connected, through proxies too. A tab that answers nothing
  for a minute, because the computer slept or the network went away, is
  disconnected. `ping_interval` and `idle_timeout`, in milliseconds,
  change both.

The code is one module, `examples/web_shell/uk_web_shell.erl`. To change
what each tab runs, change the `unkernel_beam:spawn/4` call in its `init/2`.

## Check it

The test suite plays a browser against a real machine, on the backend
`UNKERNEL_BACKEND` names:

```sh
UNKERNEL_BOOT=1 rebar3 as examples ct --dir examples/web_shell/test
```

## Notes

- The shell runs as root inside the guest. The guest is isolated from
  your computer, but it can reach the directories you shared with it, and
  the network if you turned it on.
- The page needs the CDN that serves xterm.js. Without internet access,
  serve those two files yourself and change the page's links.
