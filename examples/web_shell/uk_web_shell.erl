-module(uk_web_shell).
-moduledoc """
Example: a shell inside a guest machine, in a web browser.

A small web server, built with [Livery](https://github.com/benoitc/livery),
serves a page with a terminal (xterm.js) at `/`, and a WebSocket at
`/shell`. Each browser tab that connects gets a shell of its own inside the
same machine, as separate SSH logins would. Keystrokes go to the guest as
they are typed, and what the guest prints comes back to the page. Closing
the tab ends that shell; typing `exit` closes the tab's connection.

It runs in the `examples` profile, which adds Livery:

```sh
rebar3 as examples shell
```

```erlang
{ok, Shell} = uk_web_shell:start(#{machine => #{backend => nif}}).
%% open http://127.0.0.1:8722/
ok = uk_web_shell:stop(Shell).
```

The guide is `docs/web-shell.md`. The guest's shell runs as root: read the
guide's notes before letting another computer reach it.
""".
-behaviour(ws_handler).

-export([start/0, start/1, stop/1, main/1, args/1, handler/2]).
-export([init/2, handle_in/2, handle_info/2, terminate/2]).

-define(PORT, 8722).
%% A page cannot send pings itself: the server pings, the browser answers
%% each with a pong, and a connection that answers nothing for the idle
%% timeout is closed.
-define(PING_INTERVAL, 20000).
-define(IDLE_TIMEOUT, 60000).
-define(COLS, 80).
-define(ROWS, 24).

-doc #{equiv => start(#{})}.
start() -> start(#{}).

-doc """
Boot a machine and serve its shell. `Opts`:

- `port`: the port to listen on; unless set, the `UK_WEB_SHELL_PORT`
  environment variable, or 8722;
- `ip`: the address to listen on, `{127, 0, 0, 1}` unless set, so only
  this computer can connect;
- `token`: a binary; when set, the page and the WebSocket answer only
  requests that carry it as `?token=...`;
- `machine`: the options `unkernel_beam:boot/1` takes, `#{}` unless set;
- `vm`: a machine already running, to serve instead of booting one. It is
  left running by `stop/1`;
- `ping_interval`: how often, in milliseconds, the server pings each
  browser to keep its connection alive, 20000 unless set;
- `idle_timeout`: how long, in milliseconds, a connection may stay silent,
  pongs included, before it is closed, 60000 unless set. It must be longer
  than `ping_interval`.

Returns a handle for `stop/1`.
""".
start(Opts) ->
    {ok, _} = application:ensure_all_started([unkernel_beam, livery]),
    {Vm, Owned} = case maps:find(vm, Opts) of
                      {ok, V} ->
                          {V, false};
                      error ->
                          {ok, V} = unkernel_beam:boot(maps:get(machine, Opts, #{})),
                          {V, true}
                  end,
    Ping = maps:get(ping_interval, Opts, ?PING_INTERVAL),
    Idle = maps:get(idle_timeout, Opts, ?IDLE_TIMEOUT),
    true = is_integer(Ping) andalso Ping > 0 andalso is_integer(Idle) andalso Idle > Ping,
    Conf = #{vm => Vm, token => maps:get(token, Opts, undefined),
             ping_interval => Ping, idle_timeout => Idle},
    Http = #{port => port(Opts), ip => maps:get(ip, Opts, {127, 0, 0, 1})},
    case livery:start_service(#{http => Http,
                                handler => fun(Req) -> ?MODULE:handler(Req, Conf) end}) of
        {ok, Service} ->
            {ok, #{service => Service, vm => Vm, owned => Owned}};
        {error, _} = E ->
            _ = Owned andalso unkernel_beam:stop(Vm),
            E
    end.

port(Opts) ->
    case maps:find(port, Opts) of
        {ok, Port} -> Port;
        error ->
            case os:getenv("UK_WEB_SHELL_PORT") of
                false -> ?PORT;
                "" -> ?PORT;
                Env -> list_to_integer(Env)
            end
    end.

-doc """
Serve until the node stops: what `make web-shell` runs. `Args`, as the
command line gives them: `port=N`, `backend=nif|wasmtime|wasm`,
`distro=alpine|debian`, `data=PATH` and `net`.
""".
main(Args) ->
    Opts = args(Args),
    {ok, _} = start(Opts),
    io:format("[uk_web_shell] serving on http://127.0.0.1:~b/; Ctrl-C quits~n", [port(Opts)]),
    receive after infinity -> ok end.

-doc "The `start/1` options for `main/1`'s command line arguments.".
args(Args) ->
    lists:foldl(fun arg/2, #{machine => #{}}, [atom_to_list(A) || A <- Args]).

arg("port=" ++ N, Opts) -> Opts#{port => list_to_integer(N)};
arg("backend=" ++ B, #{machine := M} = Opts) -> Opts#{machine := M#{backend => list_to_atom(B)}};
arg("distro=" ++ D, #{machine := M} = Opts) -> Opts#{machine := M#{distro => list_to_atom(D)}};
arg("data=" ++ P, #{machine := M} = Opts) -> Opts#{machine := M#{data => P}};
arg("net", #{machine := M} = Opts) -> Opts#{machine := M#{net => true}};
arg(Other, _Opts) -> error({bad_argument, Other}).

-doc "Stop serving, and stop the machine if `start/1` booted it.".
stop(#{service := Service, vm := Vm, owned := Owned}) ->
    ok = livery:stop_service(Service),
    _ = Owned andalso unkernel_beam:stop(Vm),
    ok.

-doc false.
handler(Req, #{token := Token} = Conf) ->
    case {allowed(Req, Token), livery_req:path(Req)} of
        {false, _} -> livery_resp:text(403, <<"forbidden\n">>);
        {true, <<"/">>} -> livery_resp:html(200, page());
        %% `idle_timeout' in Conf is also the session's own option.
        {true, <<"/shell">>} -> livery_ws:upgrade(Req, ?MODULE, Conf);
        {true, _} -> livery_resp:text(404, <<"not found\n">>)
    end.

allowed(_Req, undefined) ->
    true;
allowed(Req, Token) ->
    Query = case livery_req:query(Req) of
                Q when is_binary(Q) -> uri_string:dissect_query(Q);
                _ -> []
            end,
    case lists:keyfind(<<"token">>, 1, Query) of
        {_, Given} when byte_size(Given) =:= byte_size(Token) -> crypto:hash_equals(Given, Token);
        _ -> false
    end.

%%% ----------------------------------------------------- one browser tab ---

%% One shell per connection, opened by the connection's own process, which
%% then gets the shell's output and is told when it ends. A banner saying
%% what runs goes first: queued before the shell exists, it is sent before
%% anything the shell writes.
-doc false.
init(_Req, #{vm := Vm, ping_interval := Ping}) ->
    self() ! {banner, banner(Vm)},
    _ = erlang:send_after(Ping, self(), ping),
    case unkernel_beam:spawn(Vm, undefined, [], #{cols => ?COLS, rows => ?ROWS,
                                                  term => <<"xterm-256color">>}) of
        {ok, Tty} -> {ok, #{tty => Tty, ping_interval => Ping}};
        {error, Why} -> {stop, {no_shell, Why}, #{}}
    end.

%% Keystrokes come as binary messages; a new window size as the text
%% message {"resize": [Cols, Rows]}.
-doc false.
handle_in({binary, Keys}, #{tty := Tty} = St) ->
    _ = uk_tty:write(Tty, Keys),
    {ok, St};
handle_in({text, Msg}, #{tty := Tty} = St) ->
    case decode(Msg) of
        #{<<"resize">> := [Cols, Rows]} when is_integer(Cols), is_integer(Rows),
                                             Cols > 0, Rows > 0 ->
            _ = uk_tty:resize(Tty, Cols, Rows);
        _ ->
            ok
    end,
    {ok, St};
handle_in(_Frame, St) ->
    {ok, St}.

-doc false.
handle_info({banner, Banner}, St) ->
    {reply, [{binary, Banner}], St};
handle_info(ping, #{ping_interval := Ping} = St) ->
    _ = erlang:send_after(Ping, self(), ping),
    {reply, [{ping, <<>>}], St};
handle_info({unkernel_tty, Tty, {output, Bytes}}, #{tty := Tty} = St) ->
    {reply, [{binary, Bytes}], St};
handle_info({unkernel_tty, Tty, _Exit}, #{tty := Tty} = St) ->
    ok = ws:close(self(), 1000, <<"the shell exited">>),
    {ok, St};
handle_info(_Msg, St) ->
    {ok, St}.

-doc false.
terminate(_Why, #{tty := Tty}) ->
    _ = uk_tty:close(Tty),
    ok;
terminate(_Why, _St) ->
    ok.

%% unkernel_beam's version and the machine's backend, then the guest's own
%% `uname -a'.
banner(Vm) ->
    {ok, Vsn} = application:get_key(unkernel_beam, vsn),
    Uname = case unkernel_beam:exec(Vm, "uname", ["-a"]) of
                {ok, #{exit_code := 0, stdout := Out}} -> string:trim(Out);
                _ -> <<"(uname did not answer)">>
            end,
    iolist_to_binary(io_lib:format("unkernel_beam ~s, ~s backend\r\n~ts\r\n\r\n",
                                   [Vsn, uk_vm:backend(Vm), Uname])).

decode(Msg) ->
    try json:decode(Msg)
    catch error:_ -> undefined
    end.

%%% ---------------------------------------------------------------- page ---

%% xterm.js draws the terminal; it is loaded from a CDN, pinned.
page() ->
    <<"<!doctype html>
<html lang=\"en\">
<head>
<meta charset=\"utf-8\">
<title>Guest shell</title>
<link rel=\"stylesheet\" href=\"https://cdn.jsdelivr.net/npm/@xterm/xterm@5.5.0/css/xterm.css\">
<script src=\"https://cdn.jsdelivr.net/npm/@xterm/xterm@5.5.0/lib/xterm.js\"></script>
<script src=\"https://cdn.jsdelivr.net/npm/@xterm/addon-fit@0.10.0/lib/addon-fit.js\"></script>
<style>html, body, #term { height: 100%; margin: 0; background: #000; }</style>
</head>
<body>
<div id=\"term\"></div>
<script>
const term = new Terminal({cursorBlink: true});
const fit = new FitAddon.FitAddon();
term.loadAddon(fit);
term.open(document.getElementById('term'));
fit.fit();
const scheme = location.protocol === 'https:' ? 'wss' : 'ws';
const ws = new WebSocket(scheme + '://' + location.host + '/shell' + location.search);
ws.binaryType = 'arraybuffer';
const encoder = new TextEncoder();
const sendSize = () => {
  if (ws.readyState === WebSocket.OPEN) ws.send(JSON.stringify({resize: [term.cols, term.rows]}));
};
ws.onopen = () => { sendSize(); term.focus(); };
ws.onmessage = (e) => term.write(new Uint8Array(e.data));
ws.onclose = () => term.write('\\r\\n[connection closed]\\r\\n');
term.onData((d) => { if (ws.readyState === WebSocket.OPEN) ws.send(encoder.encode(d)); });
term.onResize(sendSize);
window.addEventListener('resize', () => fit.fit());
</script>
</body>
</html>
">>.
