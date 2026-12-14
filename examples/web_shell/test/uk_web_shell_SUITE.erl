-module(uk_web_shell_SUITE).
-moduledoc """
The web shell example (`uk_web_shell`), driven as a browser would: the page,
then WebSocket connections that type into a guest shell and read it back.
It boots the kernel, so it runs when `UNKERNEL_BOOT=1` is set, on the
backend `UNKERNEL_BACKEND` names:

```sh
UNKERNEL_BOOT=1 rebar3 as examples ct --dir examples/web_shell/test
```
""".
-behaviour(ws_handler).

-include_lib("common_test/include/ct.hrl").

-export([all/0, suite/0, init_per_suite/1, end_per_suite/1]).
-export([the_page_is_served/1, a_banner_says_what_runs/1, a_command_runs/1, each_tab_has_its_own_shell/1,
         a_resize_reaches_the_shell/1, exit_closes_the_connection/1,
         a_token_is_required_when_set/1, a_quiet_connection_is_kept_alive/1,
         the_port_can_come_from_the_environment/1, make_arguments_become_options/1]).
%% The test's own WebSocket client.
-export([init/2, handle_in/2, handle_info/2, terminate/2]).

-define(WAIT, 60000).

suite() -> [{timetrap, {minutes, 15}}].

all() ->
    [the_page_is_served, a_banner_says_what_runs, a_command_runs, each_tab_has_its_own_shell,
     a_resize_reaches_the_shell, exit_closes_the_connection,
     a_token_is_required_when_set, a_quiet_connection_is_kept_alive,
     the_port_can_come_from_the_environment, make_arguments_become_options].

init_per_suite(Config) ->
    Kernel = filename:join(code:priv_dir(unkernel_beam), "unkernel.wasm"),
    case {os:getenv("UNKERNEL_BOOT"), filelib:is_regular(Kernel)} of
        {"1", true} ->
            {ok, _} = application:ensure_all_started([inets, ws]),
            Port = free_port(),
            {Holder, Shell} = hold(#{port => Port}),
            %% The first shell waits for the guest to boot.
            #{vm := Vm} = Shell,
            {ok, #{exit_code := 0}} = unkernel_beam:exec(Vm, "true", [], #{timeout => ?WAIT * 10}),
            [{holder, Holder}, {shell, Shell}, {port, Port} | Config];
        {"1", false} ->
            {fail, "UNKERNEL_BOOT=1 but no priv/unkernel.wasm: run make fetch"};
        _ ->
            {skip, "set UNKERNEL_BOOT=1 to boot the kernel"}
    end.

end_per_suite(Config) ->
    Holder = ?config(holder, Config),
    Ref = monitor(process, Holder),
    Holder ! stop,
    receive {'DOWN', Ref, process, Holder, _} -> ok end.

%%% --------------------------------------------------------------- cases ---

the_page_is_served(Config) ->
    {ok, {{_, 200, _}, Headers, Body}} =
        httpc:request(get, {url(Config, "/"), []}, [], [{body_format, binary}]),
    "text/html" ++ _ = proplists:get_value("content-type", Headers),
    {_, _} = binary:match(Body, <<"xterm">>),
    {ok, {{_, 404, _}, _, _}} = httpc:request(url(Config, "/nothing")).

%% Before the prompt: the version, the backend and the guest's uname.
a_banner_says_what_runs(Config) ->
    C = connect(Config, "/shell"),
    #{vm := Vm} = ?config(shell, Config),
    Backend = atom_to_binary(uk_vm:backend(Vm)),
    Out = read_until(C, <<"\r\n\r\n">>),
    <<"unkernel_beam ", _/binary>> = Out,
    {_, _} = binary:match(Out, <<Backend/binary, " backend">>),
    {_, _} = binary:match(Out, <<"Linux unkernel ">>),
    ok = ws:close(C, 1000, <<>>).

a_command_runs(Config) ->
    C = connect(Config, "/shell"),
    ok = type(C, <<"echo web-$((6*7))\r">>),
    _ = read_until(C, <<"web-42">>),
    ok = ws:close(C, 1000, <<>>).

%% Two tabs, two shells: two process ids.
each_tab_has_its_own_shell(Config) ->
    [A, B] = [connect(Config, "/shell") || _ <- [1, 2]],
    Pids = [begin
                ok = type(C, <<"echo pid-$$-end\r">>),
                %% The shell echoes the line as typed first, `pid-$$-end'.
                read_until_match(C, <<"pid-([0-9]+)-end">>, <<>>)
            end || C <- [A, B]],
    2 = length(lists:usort(Pids)),
    _ = [ws:close(C, 1000, <<>>) || C <- [A, B]].

a_resize_reaches_the_shell(Config) ->
    C = connect(Config, "/shell"),
    ok = ws:send(C, {text, <<"{\"resize\": [101, 33]}">>}),
    ok = type(C, <<"stty size\r">>),
    _ = read_until(C, <<"33 101">>),
    ok = ws:close(C, 1000, <<>>).

exit_closes_the_connection(Config) ->
    C = connect(Config, "/shell"),
    ok = type(C, <<"exit\r">>),
    receive {ws_closed, C, {remote, 1000, <<"the shell exited">>}} -> ok
    after ?WAIT -> ct:fail(not_closed)
    end.

a_token_is_required_when_set(Config) ->
    Port = free_port(),
    #{vm := Vm} = ?config(shell, Config),
    {ok, Shell} = uk_web_shell:start(#{port => Port, vm => Vm, token => <<"s3cret">>}),
    try
        Base = "http://127.0.0.1:" ++ integer_to_list(Port),
        {ok, {{_, 403, _}, _, _}} = httpc:request(Base ++ "/"),
        {ok, {{_, 403, _}, _, _}} = httpc:request(Base ++ "/?token=wrong!"),
        {ok, {{_, 200, _}, _, _}} = httpc:request(Base ++ "/?token=s3cret"),
        {error, _} = ws:connect(ws_url(Port, "/shell"), client_opts()),
        {ok, C} = ws:connect(ws_url(Port, "/shell?token=s3cret"), client_opts()),
        ok = type(C, <<"echo ok-$((1+1))\r">>),
        _ = read_until(C, <<"ok-2">>),
        ok = ws:close(C, 1000, <<>>)
    after
        %% The machine is the suite's: this one only stops serving.
        ok = uk_web_shell:stop(Shell)
    end,
    true = is_process_alive(Vm).

%% The server pings every 200 ms and closes a connection silent for 1 s:
%% the client's automatic pongs keep a tab where nobody types open, well
%% past that second.
a_quiet_connection_is_kept_alive(Config) ->
    Port = free_port(),
    #{vm := Vm} = ?config(shell, Config),
    {ok, Shell} = uk_web_shell:start(#{port => Port, vm => Vm,
                                       ping_interval => 200, idle_timeout => 1000}),
    try
        {ok, C} = ws:connect(ws_url(Port, "/shell"), client_opts()),
        _ = [receive {ws_frame, C, {ping, _}} -> ok
             after 2000 -> ct:fail(no_ping)
             end || _ <- lists:seq(1, 8)],
        receive {ws_closed, C, Why} -> ct:fail({closed, Why}) after 0 -> ok end,
        ok = type(C, <<"echo alive-$((2+3))\r">>),
        _ = read_until(C, <<"alive-5">>),
        ok = ws:close(C, 1000, <<>>)
    after
        ok = uk_web_shell:stop(Shell)
    end.

the_port_can_come_from_the_environment(Config) ->
    Port = free_port(),
    #{vm := Vm} = ?config(shell, Config),
    true = os:putenv("UK_WEB_SHELL_PORT", integer_to_list(Port)),
    try
        {ok, Shell} = uk_web_shell:start(#{vm => Vm}),
        try
            {ok, {{_, 200, _}, _, _}} =
                httpc:request("http://127.0.0.1:" ++ integer_to_list(Port) ++ "/")
        after
            ok = uk_web_shell:stop(Shell)
        end
    after
        true = os:unsetenv("UK_WEB_SHELL_PORT")
    end.

%% What `make web-shell PORT=9000 BACKEND=nif DISTRO=alpine DATA=... NET=1`
%% passes on the command line.
make_arguments_become_options(_Config) ->
    #{port := 9000, machine := #{backend := nif, distro := alpine,
                                  data := "python.img", net := true}} =
        uk_web_shell:args(['port=9000', 'backend=nif', 'distro=alpine',
                           'data=python.img', net]),
    #{machine := M} = uk_web_shell:args([]),
    0 = map_size(M),
    {bad_argument, "colour=blue"} =
        try uk_web_shell:args(['colour=blue']) catch error:Why -> Why end.

%%% ------------------------------------------------------------- helpers ---

%% The service and its machine are linked to the process that starts them,
%% and init_per_suite's process ends when it returns: a holder keeps them
%% for the whole suite.
hold(Opts) ->
    Self = self(),
    Holder = spawn(fun() ->
                           {ok, Shell} = uk_web_shell:start(Opts),
                           Self ! {held, self(), Shell},
                           receive stop -> ok = uk_web_shell:stop(Shell) end
                   end),
    receive {held, Holder, Shell} -> {Holder, Shell}
    after ?WAIT -> ct:fail(no_shell)
    end.

connect(Config, Path) ->
    {ok, C} = ws:connect(ws_url(?config(port, Config), Path), client_opts()),
    C.

client_opts() ->
    #{handler => ?MODULE, handler_opts => #{test => self()}, timeout => ?WAIT}.

type(C, Keys) -> ws:send(C, {binary, Keys}).

%% Everything the shell wrote on connection C, up to and including Want.
read_until(C, Want) -> read_until(C, Want, <<>>).

read_until(C, Want, Acc) ->
    case binary:match(Acc, Want) of
        {_, _} -> Acc;
        nomatch ->
            receive {ws_frame, C, {binary, B}} -> read_until(C, Want, <<Acc/binary, B/binary>>)
            after ?WAIT -> ct:fail({never_saw, Want, Acc})
            end
    end.

read_until_match(C, Re, Acc) ->
    case re:run(Acc, Re, [{capture, all_but_first, binary}]) of
        {match, [Value]} -> Value;
        nomatch ->
            receive {ws_frame, C, {binary, B}} -> read_until_match(C, Re, <<Acc/binary, B/binary>>)
            after ?WAIT -> ct:fail({never_saw, Re, Acc})
            end
    end.

url(Config, Path) -> "http://127.0.0.1:" ++ integer_to_list(?config(port, Config)) ++ Path.

ws_url(Port, Path) -> "ws://127.0.0.1:" ++ integer_to_list(Port) ++ Path.

free_port() ->
    {ok, L} = gen_tcp:listen(0, [{ip, {127, 0, 0, 1}}]),
    {ok, Port} = inet:port(L),
    ok = gen_tcp:close(L),
    Port.

%%% ------------------------------------------- the test's WebSocket client ---

-doc false.
init(_Req, #{test := Test}) -> {ok, #{test => Test}}.

-doc false.
handle_in(Frame, #{test := Test} = St) ->
    Test ! {ws_frame, self(), Frame},
    {ok, St}.

-doc false.
handle_info(_Msg, St) -> {ok, St}.

-doc false.
terminate(Why, #{test := Test}) ->
    Test ! {ws_closed, self(), Why},
    ok.
