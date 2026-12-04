#!/usr/bin/env escript
%% Run from the repository root after "make alpine unit".
-mode(compile).

main([PortArg, Jit, Repos, Mode]) when
        (Jit =:= "on" orelse Jit =:= "off"),
        (Repos =:= "main" orelse Repos =:= "both"),
        (Mode =:= "time" orelse Mode =:= "sample") ->
    Port = list_to_integer(PortArg),
    true = Port > 0 andalso Port =< 65535,
    ok = code:add_paths(filelib:wildcard("_build/default/lib/*/ebin")),
    {ok, Vm} = unkernel_beam:boot(#{distro => alpine, memory_mib => 512,
                                    jit => Jit =:= "on", net => #{host_loopback => true}}),
    try
        run(Vm, "true", []),
        Base = "http://10.0.2.2:" ++ integer_to_list(Port) ++ "/v3.24/",
        URLs = case Repos of "both" -> [Base ++ "main", Base ++ "community"]; "main" -> [Base ++ "main"] end,
        Setup = "printf '%s\\n' " ++ string:join(URLs, " ") ++
                " > /etc/apk/repositories && mkdir -p /tmp/apk-cache && ! apk info -e jq",
        run(Vm, "sh", ["-c", Setup]),
        Slots = profile_slots(Mode),
        io:format("jit=~s repositories=~s mode=~s~n", [Jit, Repos, Mode]),
        Index = phase(Vm, update, ["update"], Slots),
        true = lists:all(fun(URL) -> binary:match(Index, list_to_binary(URL)) =/= nomatch end, URLs),
        phase(Vm, install, ["add", "jq"], Slots),
        <<"42\n">> = run(Vm, "jq", ["-n", "6*7"])
    after
        unkernel_beam:stop(Vm)
    end;
main(_) ->
    io:format(standard_error, "usage: escript bench/apk/profile.escript PORT on|off main|both time|sample~n", []),
    halt(2).

run(Vm, Cmd, Args) ->
    case unkernel_beam:exec(Vm, Cmd, Args, #{user => 0, timeout => timer:minutes(15)}) of
        {ok, #{exit_code := 0, stdout := Output}} -> Output;
        Error -> error({Cmd, Args, Error})
    end.

%% Resolve the kernel's generated BEAM module by its content identity.
%% The only other Wasm modules executing in these guest tasks are kwemu blocks.
profile_slots("time") -> off;
profile_slots("sample") ->
    {ok, Bin} = file:read_file("priv/unkernel.wasm"),
    Hash = crypto:hash(sha256, Bin),
    case [M || {M, {{sha256, H}, _ABI}, _Owners} <- wasm_code_slots:resident(), H =:= Hash] of
        [Kernel] ->
            maps:from_list([{M, case M of Kernel -> kernel_code; _ -> guest_jit_code end}
                            || M <- wasm_code_slots:slots()]);
        [] -> error({kernel_unit_missing, "run make unit before profiling"})
    end.

phase(Vm, Name, Args, Slots) ->
    Sampler = case Slots of
                  off -> off;
                  _ -> spawn_link(fun() -> sample(Vm, Slots, #{}, 0, 0) end)
              end,
    Before = uk_jit:stats(Vm),
    T0 = erlang:monotonic_time(microsecond),
    Output = try run(Vm, "apk", ["--cache-dir", "/tmp/apk-cache" | Args])
             after
                 Us = erlang:monotonic_time(microsecond) - T0,
                 io:format("~p wall_ms=~.1f jit_before=~w jit_after=~w~n",
                           [Name, Us / 1000, Before, uk_jit:stats(Vm)]),
                 finish(Sampler)
             end,
    io:put_chars(Output),
    Output.

sample(Vm, Slots, Counts, Sweeps, Empty) ->
    receive
        {stop, Parent} -> Parent ! {self(), Counts, Sweeps, Empty}
    after 9 ->
        {links, Links} = process_info(Vm, links),
        Fields = [{dictionary, uk_vm}, status, current_function],
        Hits = [maps:get(M, Slots, {M, F}) || P <- Links, is_pid(P),
                [{{dictionary, uk_vm}, Owner}, {status, S}, {current_function, {M, F, _}}]
                    <- [process_info(P, Fields)],
                Owner =:= Vm, (S =:= running orelse S =:= runnable orelse S =:= garbage_collecting)],
        Next = lists:foldl(fun(Key, Acc) -> maps:update_with(Key, fun(N) -> N + 1 end, 1, Acc) end,
                           Counts, Hits),
        sample(Vm, Slots, Next, Sweeps + 1, Empty + case Hits of [] -> 1; _ -> 0 end)
    end.

finish(off) -> ok;
finish(Pid) ->
    Pid ! {stop, self()},
    receive
        {Pid, Counts, Sweeps, Empty} ->
            Total = lists:sum(maps:values(Counts)),
            io:format("sweeps=~b without_active_task=~b active_task_samples=~b~n", [Sweeps, Empty, Total]),
            Sorted = lists:reverse(lists:sort([{N, K} || K := N <- Counts])),
            [io:format("~6b ~5.1f% ~w~n", [N, N * 100 / Total, K]) || {N, K} <- Sorted],
            ok
    end.
