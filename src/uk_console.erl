-module(uk_console).
-moduledoc """
The guest's console: where its output goes, and what you type into it.

The console has one terminal end, or none:

- `stdio` is the terminal `erl` runs in, switched to raw mode so every
  keystroke reaches the guest as it is typed and the guest's own tty does the
  echoing and line editing;
- `{tcp, Port}` listens on the loopback interface instead and serves one
  connection; connect with `socat -,raw,echo=0 TCP:127.0.0.1:Port`;
- `log` writes the output to this node's standard output and reads nothing;
- `none` has no terminal: you write with `unkernel_beam:write/2` and read
  by subscribing.

Ctrl-] on a terminal end ends the session, as it does in `npx unkernel`.
On `stdio`, Ctrl-C, Ctrl-Z and Ctrl-\ go to the guest's programs, not to
the node.

Any process can subscribe: it gets `{unkernel_output, Vm, Bytes}`, first
everything kept since boot (the last MiB), then the output as it comes, as
the SDK's `vm.output` stream does.
""".

-export([start_link/2, write/2, subscribe/2, unsubscribe/2]).

%% Ctrl-]
-define(QUIT, 16#1D).
%% How much output is kept for subscribers that come later, as the SDK does.
-define(BACKLOG, 1 bsl 20).

-record(st, {dev, vm, owner, subs = #{}, backlog = queue:new(), kept = 0}).

-doc """
Start the console for machine `Vm`. `Mode`: `stdio`, `{tcp, Port}`, `log`
or `none`. `Opts`: `owner`, told `uk_console_quit` on Ctrl-]; `output`, a
pid subscribed from the start.
""".
start_link(Mode, Opts) ->
    Self = self(),
    Pid = spawn_link(fun() -> init(Mode, Opts, Self) end),
    receive {Pid, ready} -> {ok, Pid} end.

-doc "Write the guest's output, in order: returns once it is written.".
write(Pid, Bytes) ->
    Ref = monitor(process, Pid),
    Pid ! {write, self(), Ref, Bytes},
    receive
        {Ref, ok} -> demonitor(Ref, [flush]), ok;
        {'DOWN', Ref, process, Pid, _} -> ok
    end.

subscribe(Pid, Sub) -> Pid ! {subscribe, Sub}, ok.
unsubscribe(Pid, Sub) -> Pid ! {unsubscribe, Sub}, ok.

%%% ---------------------------------------------------------------- loop ---

init(Mode, Opts, Parent) ->
    Owner = maps:get(owner, Opts, undefined),
    Vm = maps:get(vm, Opts, Parent),
    Dev = device(Mode, Owner, Vm),
    St0 = #st{dev = Dev, vm = Vm, owner = Owner},
    St = case maps:get(output, Opts, undefined) of
             undefined -> St0;
             Sub -> add_sub(Sub, St0)
         end,
    Parent ! {self(), ready},
    loop(St).

device(stdio, Owner, Vm) ->
    %% `{error, enotsup}' too, which its spec leaves out, where there is no
    %% terminal to make raw: then there is none to take the keys of either.
    Raw = shell:start_interactive({noshell, raw}),
    _ = lists:member(Raw, [ok, {error, already_started}]) andalso keys_to_guest(),
    ok = io:setopts(standard_io, [binary, {encoding, latin1}]),
    spawn_link(fun() -> stdio_reader(Owner, Vm) end),
    stdio;
device(log, _Owner, _Vm) ->
    log;
device(none, _Owner, _Vm) ->
    none;
device({tcp, Port}, _Owner, _Vm) ->
    {ok, L} = gen_tcp:listen(Port, [binary, {active, false}, {reuseaddr, true},
                                    {ip, loopback}]),
    io:format("[unkernel_beam] console on 127.0.0.1:~b; "
              "connect with: socat -,raw,echo=0 TCP:127.0.0.1:~b~n", [Port, Port]),
    Self = self(),
    spawn_link(fun() -> accept(L, Self) end),
    {tcp, undefined}.

loop(#st{dev = Dev, subs = Subs, vm = Vm} = St) ->
    receive
        {write, From, Ref, Bytes} ->
            ok = put_out(Dev, Bytes),
            _ = [S ! {unkernel_output, Vm, Bytes} || S <- maps:keys(Subs)],
            From ! {Ref, ok},
            loop(keep(Bytes, St));
        {subscribe, Sub} ->
            loop(add_sub(Sub, St));
        {unsubscribe, Sub} ->
            case maps:take(Sub, Subs) of
                {Mon, Subs1} -> demonitor(Mon, [flush]), loop(St#st{subs = Subs1});
                error -> loop(St)
            end;
        {'DOWN', _, process, Sub, _} ->
            loop(St#st{subs = maps:remove(Sub, Subs)});
        {connected, S} ->
            %% Everything kept so far, then live.
            _ = gen_tcp:send(S, queue:to_list(St#st.backlog)),
            ok = inet:setopts(S, [{active, true}]),
            loop(St#st{dev = {tcp, S}});
        {tcp, S, Data} when Dev =:= {tcp, S} ->
            case binary:split(Data, <<?QUIT>>) of
                [Before, _] -> send_input(Vm, Before), quit(St);
                [All] -> send_input(Vm, All)
            end,
            loop(St);
        {tcp_closed, S} when Dev =:= {tcp, S} ->
            quit(St),
            loop(St#st{dev = {tcp, undefined}})
    end.

%% The guest's bytes are not the console's to read: a page in ISO-8859-1 is
%% not UTF-8, and `io:put_chars/2' takes a binary for UTF-8 and fails on it.
%% The terminal's device was set to pass bytes through, and `file:write/2' is
%% the call that sends them as bytes. A log's device is the node's own and
%% keeps its encoding: there, what is not UTF-8 is written as ISO-8859-1.
put_out(stdio, Bytes) ->
    file:write(standard_io, Bytes);
put_out(log, Bytes) ->
    case unicode:characters_to_binary(Bytes) of
        Bytes -> io:put_chars(standard_io, Bytes);
        _ -> file:write(standard_io, Bytes)
    end;
put_out({tcp, undefined}, _Bytes) -> ok;
put_out({tcp, S}, Bytes) -> _ = gen_tcp:send(S, Bytes), ok;
put_out(none, _Bytes) -> ok.

add_sub(Sub, #st{subs = Subs, vm = Vm, backlog = B} = St) ->
    case maps:is_key(Sub, Subs) of
        true -> St;
        false ->
            _ = [Sub ! {unkernel_output, Vm, Bytes} || Bytes <- queue:to_list(B)],
            St#st{subs = Subs#{Sub => monitor(process, Sub)}}
    end.

%% The last MiB or so: whole writes, the oldest dropped first, the newest
%% always kept.
keep(Bytes, #st{backlog = B, kept = K} = St) ->
    trim(St#st{backlog = queue:in(Bytes, B), kept = K + byte_size(Bytes)}).

trim(#st{kept = K, backlog = B} = St) when K > ?BACKLOG ->
    case queue:out(B) of
        {{value, Old}, B1} ->
            case queue:is_empty(B1) of
                true -> St;
                false -> trim(St#st{backlog = B1, kept = K - byte_size(Old)})
            end
    end;
trim(St) ->
    St.

quit(#st{owner = undefined}) -> ok;
quit(#st{owner = Owner}) -> Owner ! uk_console_quit, ok.

%%% ------------------------------------------------------------ terminal ---

%% OTP's raw mode leaves the terminal's signal keys on: Ctrl-C reaches the
%% node's BREAK handler, where the next key typed halts it, and never the
%% guest. As `npx unkernel' does, the console turns them off while it owns
%% the terminal, so the guest's tty gets Ctrl-C, Ctrl-Z and Ctrl-\ as bytes
%% and signals its own programs. They come back when the console ends; a
%% node that halts puts its terminal back as it found it anyway.
keys_to_guest() ->
    case tty_device() of
        none ->
            ok;
        Dev ->
            _ = stty(Dev, "-isig"),
            Console = self(),
            _ = spawn(fun() ->
                              Ref = monitor(process, Console),
                              receive {'DOWN', Ref, process, Console, _} -> stty(Dev, "isig") end
                      end),
            ok
    end.

%% The node's terminal, by name: what `stty' runs in has none of its own,
%% as a port's program starts in a session of its own.
tty_device() ->
    case os:type() of
        {unix, _} ->
            Name = string:trim(os:cmd("ps -o tty= -p " ++ os:getpid())),
            Dev = "/dev/" ++ Name,
            case re:run(Name, "^[A-Za-z0-9/._-]+$", [{capture, none}]) =:= match
                andalso element(1, file:read_file_info(Dev)) =:= ok of
                true -> Dev;
                false -> none
            end;
        _ ->
            none
    end.

stty(Dev, Setting) ->
    os:cmd("stty " ++ Setting ++ " < " ++ Dev ++ " 2>/dev/null").

%%% ------------------------------------------------------------- readers ---

stdio_reader(Owner, Vm) ->
    case io:get_chars(standard_io, "", 1) of
        <<?QUIT>> -> tell_quit(Owner);
        Bytes when is_binary(Bytes) ->
            uk_vm:input(Vm, Bytes),
            stdio_reader(Owner, Vm);
        eof -> tell_quit(Owner);
        {error, _} -> tell_quit(Owner)
    end.

tell_quit(undefined) -> ok;
tell_quit(Owner) -> Owner ! uk_console_quit, ok.

accept(L, Console) ->
    {ok, S} = gen_tcp:accept(L),
    ok = gen_tcp:controlling_process(S, Console),
    Console ! {connected, S}.

send_input(_Vm, <<>>) -> ok;
send_input(Vm, Bytes) -> uk_vm:input(Vm, Bytes).
