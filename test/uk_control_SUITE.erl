-module(uk_control_SUITE).
-export([all/0, private_socket/1, lifecycle/1]).

all() -> [private_socket, lifecycle].

private_socket(_) ->
    with_path(fun(Dir, Path) ->
        ok = file:change_mode(Dir, 8#755),
        {error, private_directory_required} = start_unlinked(Path),
        ok = file:change_mode(Dir, 8#700),
        {ok, Server} = uk_control:start_link(Path),
        try
            {error, eaddrinuse} = start_unlinked(Path),
            #{<<"machines">> := []} = call(Path, #{op => list}),
            #{<<"error">> := <<"invalid_json">>} = exchange(Path, <<"{\n">>),
            #{<<"error">> := <<"invalid_request">>} =
                call(Path, #{op => boot, id => <<"job">>, memory_mib => -1}),
            #{<<"error">> := <<"not_found">>} = call(Path, #{op => stop, id => <<"missing">>})
        after uk_control:stop(Server) end,
        {error, enoent} = file:read_link_info(Path),
        {ok, Again} = uk_control:start_link(Path),
        ok = uk_control:stop(Again)
    end).

lifecycle(_) ->
    case os:getenv("UNKERNEL_BOOT") of
        "1" -> with_path(fun(_, Path) -> worker(Path) end);
        _ -> {skip, "set UNKERNEL_BOOT=1 with the Linux kernel installed"}
    end.

worker(Path) ->
    {ok, Server} = uk_control:start_link(Path),
    Id = <<"ci-1">>,
    try
        #{<<"id">> := Id} = call(Path, #{op => boot, id => Id}),
        #{<<"error">> := <<"already_exists">>} = call(Path, #{op => boot, id => Id}),
        #{<<"machines">> := [Id]} = call(Path, #{op => list}),
        Exec = #{op => exec, id => Id, file => <<"sh">>, args => [<<"-s">>]},
        #{<<"exit_code">> := 3, <<"signal">> := null, <<"stdout_b64">> := Out,
          <<"stderr_b64">> := Err} =
            call(Path, Exec#{input => <<"printf '\\377'; echo err >&2; exit 3\n">>}),
        <<255>> = base64:decode(Out),
        <<"err\n">> = base64:decode(Err),
        {ok, Busy} = connect(Path),
        Waiting = Exec#{input => <<"touch /tmp/busy; sleep 120\n">>},
        ok = gen_tcp:send(Busy, [json:encode(Waiting), $\n]),
        await_marker(Path, Exec, 30),
        #{<<"id">> := Id} = call(Path, #{op => stop, id => Id}),
        {ok, End} = gen_tcp:recv(Busy, 0, 10000),
        true = is_map(json:decode(End)),
        ok = gen_tcp:close(Busy),
        #{<<"machines">> := []} = call(Path, #{op => list})
    after uk_control:stop(Server) end.

await_marker(_, _, 0) -> error(guest_command_did_not_start);
await_marker(Path, Exec, N) ->
    case call(Path, Exec#{input => <<"test -e /tmp/busy\n">>}) of
        #{<<"exit_code">> := 0} -> ok;
        #{<<"exit_code">> := 1} -> timer:sleep(100), await_marker(Path, Exec, N-1)
    end.

%% Failed start_link calls may also send an exit signal to their caller.
start_unlinked(Path) -> gen_server:start(uk_control, Path, []).

with_path(Fun) ->
    %% Common Test's priv_dir may exceed the Unix socket path length limit.
    Dir = filename:join("/tmp", "uk-ctl-" ++ binary_to_list(binary:encode_hex(crypto:strong_rand_bytes(8)))),
    ok = file:make_dir(Dir),
    try
        ok = file:change_mode(Dir, 8#700),
        Fun(Dir, filename:join(Dir, "control.sock"))
    after file:del_dir_r(Dir) end.

call(Path, Request) -> exchange(Path, [json:encode(Request), $\n]).

exchange(Path, Data) ->
    {ok, S} = connect(Path),
    try
        ok = gen_tcp:send(S, Data),
        {ok, Reply} = gen_tcp:recv(S, 0, 120000),
        json:decode(Reply)
    after gen_tcp:close(S) end.

connect(Path) ->
    gen_tcp:connect({local, Path}, 0, [binary, {active, false}, {packet, line}]).
