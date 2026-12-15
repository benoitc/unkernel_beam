#!/usr/bin/env escript
%% Offline apk index lookup in a fresh Alpine guest. See README.md beside this file.
%% Run from the repository root or from a worker stage, after the unit is built.
-mode(compile).

-define(LOOKUPS, 3).
-define(SWEEP_MS, 4).

main([Index, Jit, Mode | Rest]) when
        (Jit =:= "on" orelse Jit =:= "off"),
        (Mode =:= "time" orelse Mode =:= "sample" orelse Mode =:= "dump"),
        length(Rest) =< 1 ->
    %% A checkout of erlang_wasm is built under `checkouts', and must win.
    Ebins = filelib:wildcard("_build/default/lib/*/ebin") ++
            filelib:wildcard("_build/default/checkouts/*/ebin"),
    ok = code:add_pathsa(Ebins),
    {ok, Bytes} = file:read_file(Index),
    %% WASM_MAX_COMPILED_MODULES sizes erlang_wasm's pool of compiled-module
    %% slots (0.26.0 and later), before the application starts.
    case os:getenv("WASM_MAX_COMPILED_MODULES") of
        false -> ok;
        N -> ok = application:load(wasm),
             ok = application:set_env(wasm, max_compiled_modules, list_to_integer(N))
    end,
    T0 = erlang:monotonic_time(millisecond),
    %% UK_MEMORY chooses how the guest's memory is held; its unit must be built.
    Memory = list_to_atom(os:getenv("UK_MEMORY", "words64")),
    {ok, Vm} = unkernel_beam:boot(#{distro => alpine, memory_mib => 512, jit => Jit =:= "on",
                                    memory => Memory}),
    try
        run(Vm, "true", [], #{}),
        Kernel = uk_kernel:path(linux),
        Unit = kernel_unit(Kernel),
        header(Jit, Mode, Index, Bytes, Unit, erlang:monotonic_time(millisecond) - T0),
        io:format("memory=~s~n", [Memory]),
        %% The machine boots interpreted when its unit misses, without an error.
        Unit =/= miss orelse
            fail("the kernel's compiled unit did not load: build it before timing"),
        run(Vm, "sh", ["-c", "mkdir -p /tmp/repo/aarch64 && echo /tmp/repo > /tmp/repos && "
                             "cat > /tmp/repo/aarch64/APKINDEX.tar.gz"], #{input => Bytes}),
        Names = names(Kernel),
        case Mode of
            "dump" -> dump(Vm, Names, case Rest of [Dir] -> Dir; [] -> "." end);
            _ -> [lookup(Vm, I, Mode, Names) || I <- lists:seq(1, ?LOOKUPS)]
        end,
        io:format("jit_stats=~w~n", [uk_jit:stats(Vm)]),
        io:format("slots_loaded=~b/~b~n", slots()),
        io:format("load_end=~s~n", [load()])
    after
        unkernel_beam:stop(Vm)
    end;
main(_) ->
    io:format(standard_error,
              "usage: escript bench/apk-search/run.escript INDEX on|off time|sample|dump [DIR]~n", []),
    halt(2).

%% How many of erlang_wasm's compiled-module slots hold loaded code, of all.
slots() ->
    Names = wasm_code_slots:slots(),
    [length([M || M <- Names, code:is_loaded(M) =/= false]), length(Names)].

fail(Msg) ->
    io:format(standard_error, "apk-search: ~s~n", [Msg]),
    halt(1).

%% What ran, so a row can be matched to a build: two branches of erlang_wasm
%% with one version and one ABI are told apart by where the code was loaded from.
header(Jit, Mode, Index, Bytes, Unit, ReadyMs) ->
    _ = application:load(wasm),
    {ok, Vsn} = application:get_key(wasm, vsn),
    io:format("otp=~s erlang_wasm=~s abi=~b wasm_jit=~s~n",
              [erlang:system_info(otp_release), Vsn, wasm_jit:abi(), code:which(wasm_jit)]),
    io:format("jit=~s mode=~s index=~s index_bytes=~b index_sha256=~s~n",
              [Jit, Mode, filename:basename(Index), byte_size(Bytes), hex(Bytes)]),
    io:format("unit=~w ready_ms=~b load_start=~s~n", [Unit, ReadyMs, load()]).

hex(Bytes) -> string:lowercase(binary:encode_hex(crypto:hash(sha256, Bytes))).

load() -> string:trim(os:cmd("uptime | sed 's/.*load average[s]*: //'")).

%% The code slot that holds the kernel's compiled unit, or `miss'. An identity
%% is the content hash, alone or paired with what the unit was built for.
kernel_unit(Kernel) ->
    {ok, Bin} = file:read_file(Kernel),
    Hash = crypto:hash(sha256, Bin),
    case [M || {M, {Id, _Abi}, _Owners} <- wasm_code_slots:resident(), hash_of(Id) =:= Hash] of
        [M | _] -> M;
        [] -> miss
    end.

hash_of({sha256, H}) -> H;
hash_of({{sha256, H}, _}) -> H;
hash_of(_) -> undefined.

run(Vm, Cmd, Args, Opts) ->
    case unkernel_beam:exec(Vm, Cmd, Args, Opts#{user => 0, timeout => timer:minutes(15)}) of
        {ok, #{exit_code := 0, stdout := Output}} -> Output;
        Error -> error({Cmd, Args, Error})
    end.

lookup(Vm, I, Mode, Names) ->
    Sampler = case Mode of
                  "sample" ->
                      #{inst_id := Id} = uk_vm:context(Vm),
                      Old = maps:from_keys(tasks(Vm), true),
                      Slots = maps:from_keys(wasm_code_slots:slots(), true),
                      spawn_link(fun() -> sample(Vm, Id, Slots, Old, #{}, #{}, 0) end);
                  "time" ->
                      off
              end,
    T = erlang:monotonic_time(microsecond),
    Out = run(Vm, "apk", ["--repositories-file", "/tmp/repos", "--no-network",
                          "search", "-x", "python3"], #{}),
    Us = erlang:monotonic_time(microsecond) - T,
    <<"python3-", _/binary>> = Out,
    io:format("lookup ~b ~.3f s ~s", [I, Us / 1000000, Out]),
    case Sampler of
        off -> ok;
        _ ->
            Sampler ! {stop, self()},
            receive {Sampler, Counts, Ran, Sweeps} -> report(Counts, Ran, Sweeps, Names) end
    end.

tasks(Vm) ->
    {links, Links} = process_info(Vm, links),
    [P || P <- Links, is_pid(P)].

%% The tier and leaf of every active task, and the functions the tasks born
%% during the lookup lowered: those are the ones they ran in the interpreter.
sample(Vm, Id, Slots, Old, Counts, Ran, Sweeps) ->
    receive
        {stop, Parent} -> Parent ! {self(), Counts, Ran, Sweeps}
    after ?SWEEP_MS ->
        {Counts1, Ran1} = lists:foldl(
            fun(P, {C, R}) ->
                case process_info(P, [status, current_stacktrace, {dictionary, uk_vm}]) of
                    [{status, St}, {current_stacktrace, Stack}, {{dictionary, uk_vm}, Vm}]
                      when St =:= running; St =:= runnable; St =:= garbage_collecting ->
                        Key = class(St, Stack, Slots),
                        {maps:update_with(Key, fun(N) -> N + 1 end, 1, C),
                         interpreted(P, Id, Old, Sweeps, R)};
                    _ ->
                        {C, R}
                end
            end, {Counts, Ran}, tasks(Vm)),
        sample(Vm, Id, Slots, Old, Counts1, Ran1, Sweeps + 1)
    end.

%% Reading a task's dictionary is not free: once every eighth sweep.
interpreted(P, Id, Old, Sweeps, Ran) ->
    case is_map_key(P, Old) orelse Sweeps rem 8 =/= 0 of
        true -> Ran;
        false ->
            case process_info(P, {dictionary, {wasm_ir_keys, Id}}) of
                {_, Fs} when is_list(Fs) -> maps:merge(Ran, maps:from_keys(Fs, true));
                _ -> Ran
            end
    end.

class(garbage_collecting, _, _) -> {collection, none};
class(_, [], _) -> {other, none};
class(_, [{M, F, A, _} | _] = Stack, Slots) ->
    Leaf = case is_map_key(M, Slots) of true -> {generated, M, F, A}; false -> {M, F, A} end,
    {tier(Stack, Slots), Leaf}.

%% The nearest wasm frame says which tier is running.
tier([], _) -> other;
tier([{wasm_exec, F, _, _} | _], _) when F =:= run; F =:= run1; F =:= run2 -> interpreter;
tier([{M, _, _, _} | T], Slots) ->
    case is_map_key(M, Slots) of true -> compiled; false -> tier(T, Slots) end.

report(Counts, Ran, Sweeps, Names) ->
    Total = max(1, lists:sum(maps:values(Counts))),
    io:format("  sweeps=~b active_samples=~b~n", [Sweeps, Total]),
    Tiers = maps:fold(fun({T, _}, N, A) -> maps:update_with(T, fun(X) -> X + N end, N, A) end,
                      #{}, Counts),
    [io:format("  tier ~-12w ~6b ~5.1f%~n", [T, N, N * 100 / Total])
     || {N, T} <- lists:reverse(lists:sort([{N, T} || T := N <- Tiers]))],
    [io:format("  ~6b ~5.1f% ~ts~n", [N, N * 100 / Total, leaf(K, Names)])
     || {N, K} <- lists:sublist(lists:reverse(lists:sort([{N, K} || K := N <- Counts])), 30)],
    Fs = lists:sort(maps:keys(Ran)),
    Emu = [maps:get(F, Names) || F <- Fs, is_emulator(maps:get(F, Names, <<>>))],
    io:format("  ran_interpreted=~b emulator=~b~n", [length(Fs), length(Emu)]),
    [io:format("  interpreted ~s~n", [N]) || N <- Emu],
    ok.

%% A function of a unit is named after its position in the unit's list. A
%% continuation's name says only its nesting depth and arity.
leaf({Tier, {generated, M, F, A}}, Names) ->
    S = atom_to_list(F),
    Name = case re:run(S, "^wasm_f_([0-9]+)", [{capture, all_but_first, list}]) of
               {match, [K]} ->
                   case wasm_code_slots:functions(M) of
                       {ok, Fs} -> maps:get(lists:nth(list_to_integer(K) + 1, Fs), Names, <<"?">>);
                       _ -> <<"?">>
                   end;
               nomatch ->
                   <<"continuation">>
           end,
    io_lib:format("~w ~w:~s/~b ~s", [Tier, M, S, A, Name]);
leaf(Key, _) ->
    io_lib:format("~w", [Key]).

is_emulator(Name) -> binary:match(Name, [<<"a64.">>, <<"emu.">>, <<"kw_">>]) =/= nomatch.

%% The Core Erlang erlang_wasm generates for the two functions the emulator
%% spends its time in: `erlc +from_core -S' on one gives its BEAM assembly.
dump(Vm, Names, Dir) ->
    [Task | _] = tasks(Vm),
    {_, Inst} = process_info(Task, {dictionary, uk_inst}),
    ok = filelib:ensure_path(Dir),
    [begin
         [Idx] = [I || I := N <- Names, N =:= Name],
         case wasm_jit:dump(Inst, Idx) of
             {error, Why} ->
                 io:format("dump ~s ~b ~p~n", [Name, Idx, Why]);
             Core ->
                 File = filename:join(Dir, File0),
                 ok = file:write_file(File, Core),
                 io:format("dump ~s ~b ~b bytes ~s~n", [Name, Idx, iolist_size(Core), File])
         end
     end || {Name, File0} <- [{<<"kw_run">>, "kw_run.core"},
                              {<<".La64.decode.exec">>, "decode_exec.core"}]],
    ok.

%% Function index => name, from the kernel's name section.
names(Path) ->
    {ok, <<"\0asm", _Version:32, Sections/binary>>} = file:read_file(Path),
    name_section(Sections).

name_section(<<>>) -> #{};
name_section(<<Id, B/binary>>) ->
    {Len, B1} = leb(B),
    <<Body:Len/binary, Rest/binary>> = B1,
    case Id of
        0 ->
            {NLen, B2} = leb(Body),
            case B2 of
                <<"name", Payload/binary>> when NLen =:= 4 -> name_sub(Payload);
                _ -> name_section(Rest)
            end;
        _ ->
            name_section(Rest)
    end.

name_sub(<<>>) -> #{};
name_sub(<<Id, B1/binary>>) ->
    {Len, B2} = leb(B1),
    <<Body:Len/binary, Rest/binary>> = B2,
    case Id of
        1 -> {N, B3} = leb(Body), fnames(N, B3, #{});
        _ -> name_sub(Rest)
    end.

fnames(0, _, Acc) -> Acc;
fnames(N, B, Acc) ->
    {Idx, B1} = leb(B),
    {L, B2} = leb(B1),
    <<Name:L/binary, B3/binary>> = B2,
    fnames(N - 1, B3, Acc#{Idx => Name}).

leb(B) -> leb(B, 0, 0).
leb(<<0:1, V:7, R/binary>>, Acc, Sh) -> {Acc bor (V bsl Sh), R};
leb(<<1:1, V:7, R/binary>>, Acc, Sh) -> leb(R, Acc bor (V bsl Sh), Sh + 7).
