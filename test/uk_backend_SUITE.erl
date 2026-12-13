-module(uk_backend_SUITE).
-moduledoc """
Backend selection (`wasm`, `wasmtime`, `nif`), error paths, and snapshot
portability between backends. The `nif` cases need the compiled kernel
(`make nif`) and skip without it.
""".

-include_lib("common_test/include/ct.hrl").

-export([all/0, suite/0]).
-export([resolve_and_refusals/1, wasmtime_boot_and_prewarm/1,
         cross_backend_snapshot_and_restore/1, nif_refuses_other_kernels/1,
         nif_boot_and_prewarm/1, nif_snapshots_cross_every_backend/1,
         nif_stop_storm/1]).

suite() -> [{timetrap, {minutes, 10}}].

all() ->
    [resolve_and_refusals, wasmtime_boot_and_prewarm,
     cross_backend_snapshot_and_restore, nif_refuses_other_kernels,
     nif_boot_and_prewarm, nif_snapshots_cross_every_backend, nif_stop_storm].

resolve_and_refusals(_Config) ->
    process_flag(trap_exit, true),
    SavedEnv = os:getenv("UNKERNEL_BACKEND"),
    SavedApp = application:get_env(unkernel_beam, backend),
    try
        os:unsetenv("UNKERNEL_BACKEND"),
        application:unset_env(unkernel_beam, backend),
        wasm = uk_backend:default(),
        {ok, wasm} = uk_backend:resolve(#{}),
        {ok, wasm} = uk_backend:resolve(#{backend => wasm}),
        {ok, wasmtime} = uk_backend:resolve(#{backend => wasmtime}),
        {ok, nif} = uk_backend:resolve(#{backend => nif}),
        os:putenv("UNKERNEL_BACKEND", "nif"),
        nif = uk_backend:default(),
        os:unsetenv("UNKERNEL_BACKEND"),
        {error, {backend, bogus}} = uk_backend:resolve(#{backend => bogus}),
        {error, {backend, bogus}} = unkernel_beam:boot(#{backend => bogus}),
        {error, {backend, bogus}} = unkernel_beam:prewarm(linux, #{backend => bogus}),
        {error, {jit, unsupported_on_wasmtime}} =
            unkernel_beam:boot(#{backend => wasmtime, jit => true}),
        {error, {jit, unsupported_on_nif}} =
            unkernel_beam:boot(#{backend => nif, jit => true}),
        ok
    after
        case SavedEnv of
            false -> os:unsetenv("UNKERNEL_BACKEND");
            Val -> os:putenv("UNKERNEL_BACKEND", Val)
        end,
        case SavedApp of
            undefined -> application:unset_env(unkernel_beam, backend);
            {ok, B} -> application:set_env(unkernel_beam, backend, B)
        end
    end.

wasmtime_boot_and_prewarm(_Config) ->
    require_boot(fun() ->
        {ok, Holder} = unkernel_beam:prewarm(linux, #{backend => wasmtime}),
        try
            1 = uk_backend:claims(wasmtime, Holder),
            {ok, Vm} = unkernel_beam:boot(#{backend => wasmtime, output => self()}),
            try
                wasmtime = uk_vm:backend(Vm),
                receive
                    {unkernel_output, Vm, Banner} ->
                        {_, _} = binary:match(Banner, <<"erlang_wasmtime, cranelift">>)
                after 5000 -> ct:fail(no_banner)
                end,
                {ok, #{stdout := <<"Linux\n">>, exit_code := 0}} =
                    unkernel_beam:exec(Vm, "uname", ["-s"], #{timeout => timer:minutes(5)})
            after
                ok = unkernel_beam:stop(Vm)
            end
        after
            ok = unkernel_beam:release_kernel(Holder)
        end
    end).

%% A snapshot saved on `wasmtime` restores on `wasm`, and a snapshot saved on
%% `wasm` restores back on `wasmtime`.
cross_backend_snapshot_and_restore(Config) ->
    require_boot(fun() ->
        Snap1 = filename:join(?config(priv_dir, Config), "from-wasmtime.snap"),
        Snap2 = filename:join(?config(priv_dir, Config), "from-wasm.snap"),
        {ok, Vm1} = unkernel_beam:boot(#{backend => wasmtime}),
        unlink(Vm1),
        {ok, #{exit_code := 0}} =
            unkernel_beam:exec(Vm1, "sh", ["-c", "echo wt > /tmp/trace"],
                               #{timeout => timer:minutes(5)}),
        ok = unkernel_beam:snapshot(Vm1, Snap1, #{stop => true}),
        {ok, Vm2} = unkernel_beam:boot(#{backend => wasm, restore => Snap1}),
        try
            wasm = uk_vm:backend(Vm2),
            {ok, #{stdout := <<"wt\n">>, exit_code := 0}} =
                unkernel_beam:exec(Vm2, "cat", ["/tmp/trace"], #{timeout => timer:minutes(10)}),
            {ok, #{exit_code := 0}} =
                unkernel_beam:exec(Vm2, "sh", ["-c", "echo ew >> /tmp/trace"],
                                   #{timeout => timer:minutes(5)}),
            ok = unkernel_beam:snapshot(Vm2, Snap2, #{stop => true})
        after
            ok = unkernel_beam:stop(Vm2)
        end,
        {ok, Vm3} = unkernel_beam:boot(#{backend => wasmtime, restore => Snap2}),
        try
            wasmtime = uk_vm:backend(Vm3),
            {ok, #{stdout := <<"wt\new\n">>, exit_code := 0}} =
                unkernel_beam:exec(Vm3, "cat", ["/tmp/trace"], #{timeout => timer:minutes(5)})
        after
            ok = unkernel_beam:stop(Vm3)
        end
    end).

%% A kernel the compiled modules were not built from is refused, here and as
%% a machine's `module`, before anything runs.
nif_refuses_other_kernels(Config) ->
    process_flag(trap_exit, true),
    Other = <<"\0asm", 1:32/little>>,
    Path = filename:join(?config(priv_dir, Config), "other.wasm"),
    ok = file:write_file(Path, Other),
    %% Bytes no built module came from: refused, or nothing to compare with.
    case lists:any(fun nif_built/1, [linux, freebsd]) of
        true ->
            {error, {nif_kernel_mismatch, #{kernel_sha256 := _, built := [_ | _]}}} =
                uk_backend:load(nif, Other),
            {error, {kernel, Path, {nif_kernel_mismatch, _}}} =
                unkernel_beam:boot(#{backend => nif, module => Path});
        false ->
            {error, nif_not_built} = uk_backend:load(nif, Other)
    end,
    %% Linux's own kernel: its module, or the answer that it is not built,
    %% whether or not the kernel itself was fetched.
    case nif_built(linux) of
        true ->
            {ok, #{module := uk_linux_nif}} =
                uk_wasm2nif:load(filename:join(code:priv_dir(unkernel_beam), "unkernel.wasm"));
        false ->
            {error, {kernel, _, {nif_not_built, linux}}} = unkernel_beam:boot(#{backend => nif})
    end.

nif_boot_and_prewarm(_Config) ->
    require_nif(fun() ->
        {ok, Holder} = unkernel_beam:prewarm(linux, #{backend => nif}),
        try
            1 = uk_backend:claims(nif, Holder),
            {ok, Vm} = unkernel_beam:boot(#{backend => nif, output => self()}),
            try
                nif = uk_vm:backend(Vm),
                receive
                    {unkernel_output, Vm, Banner} ->
                        {_, _} = binary:match(Banner, <<"wasm2nif, native C">>)
                after 5000 -> ct:fail(no_banner)
                end,
                {ok, #{stdout := <<"Linux\n">>, exit_code := 0}} =
                    unkernel_beam:exec(Vm, "uname", ["-s"], #{timeout => timer:minutes(5)}),
                #{tasks := Tasks, parked := Parked} = uk_vm:info(Vm),
                Tasks = Parked + 1
            after
                ok = unkernel_beam:stop(Vm)
            end
        after
            ok = unkernel_beam:release_kernel(Holder)
        end
    end).

%% A snapshot saved on `wasm` restores on `nif`, and one saved on `nif`
%% restores on `wasmtime` and on `wasm`.
nif_snapshots_cross_every_backend(Config) ->
    require_nif(fun() ->
        Dir = ?config(priv_dir, Config),
        FromWasm = filename:join(Dir, "nif-from-wasm.snap"),
        FromNif = filename:join(Dir, "nif-from-nif.snap"),
        Wait = #{timeout => timer:minutes(10)},
        {ok, Vm1} = unkernel_beam:boot(#{backend => wasm}),
        unlink(Vm1),
        {ok, #{exit_code := 0}} =
            unkernel_beam:exec(Vm1, "sh", ["-c", "echo w > /tmp/trace"], Wait),
        ok = unkernel_beam:snapshot(Vm1, FromWasm, #{stop => true}),
        {ok, Vm2} = unkernel_beam:boot(#{backend => nif, restore => FromWasm}),
        unlink(Vm2),
        nif = uk_vm:backend(Vm2),
        {ok, #{stdout := <<"w\n">>}} = unkernel_beam:exec(Vm2, "cat", ["/tmp/trace"], Wait),
        {ok, #{exit_code := 0}} =
            unkernel_beam:exec(Vm2, "sh", ["-c", "echo n >> /tmp/trace"], Wait),
        ok = unkernel_beam:snapshot(Vm2, FromNif, #{stop => true}),
        _ = [begin
                 {ok, Vm} = unkernel_beam:boot(#{backend => B, restore => FromNif}),
                 try
                     B = uk_vm:backend(Vm),
                     {ok, #{stdout := <<"w\nn\n">>, exit_code := 0}} =
                         unkernel_beam:exec(Vm, "cat", ["/tmp/trace"], Wait)
                 after
                     ok = unkernel_beam:stop(Vm)
                 end
             end || B <- [wasmtime, wasm]],
        ok
    end).

%% Machines stopped at any point, booting or busy in a program, leave no
%% instance running: the node's dirty CPU schedulers go idle again, its
%% memory comes back, and a machine booted afterwards runs.
nif_stop_storm(_Config) ->
    require_nif(fun() ->
        Rounds = 40,
        Rss0 = rss_mib(),
        _ = [storm_round(I) || I <- lists:seq(1, Rounds)],
        erlang:garbage_collect(),
        Rss1 = rss_mib(),
        ct:log("RSS: ~b MiB before, ~b MiB after ~b machines", [Rss0, Rss1, Rounds]),
        true = Rss1 - Rss0 < 256,
        true = dirty_cpu_idle(),
        {ok, Vm} = unkernel_beam:boot(#{backend => nif}),
        try
            {ok, #{exit_code := 0}} = unkernel_beam:exec(Vm, "true", [])
        after
            ok = unkernel_beam:stop(Vm)
        end
    end).

storm_round(I) ->
    {ok, Vm} = unkernel_beam:boot(#{backend => nif}),
    unlink(Vm),
    case I rem 2 of
        %% Mid-boot.
        0 ->
            timer:sleep(rand:uniform(150));
        %% Mid-program, busy in the kernel and the emulator.
        1 ->
            _ = spawn(fun() ->
                              try
                                  unkernel_beam:exec(Vm, "sh", ["-c", "seq 200000 | sha256sum"],
                                                     #{timeout => timer:minutes(2)})
                              catch
                                  _:_ -> stopped
                              end
                      end),
            timer:sleep(100 + rand:uniform(200))
    end,
    ok = unkernel_beam:stop(Vm),
    false = is_process_alive(Vm).

rss_mib() ->
    Out = os:cmd("ps -o rss= -p " ++ os:getpid()),
    list_to_integer(string:trim(Out)) div 1024.

%% A fiber left running would keep its dirty CPU scheduler busy for good;
%% other dirty work, such as the collection of a large heap, comes and goes.
%% So some second within the next five must find every one of them idle.
dirty_cpu_idle() ->
    lists:any(fun(_) -> dirty_cpu_idle_once() end, lists:seq(1, 5)).

dirty_cpu_idle_once() ->
    Normal = erlang:system_info(schedulers),
    Dirty = erlang:system_info(dirty_cpu_schedulers),
    Old = erlang:system_flag(scheduler_wall_time, true),
    try
        S0 = lists:sort(erlang:statistics(scheduler_wall_time_all)),
        timer:sleep(1000),
        S1 = lists:sort(erlang:statistics(scheduler_wall_time_all)),
        Busy = [{Id, (A1 - A0) / (T1 - T0)}
                || {{Id, A0, T0}, {Id, A1, T1}} <- lists:zip(S0, S1),
                   Id > Normal, Id =< Normal + Dirty, T1 > T0],
        ct:log("dirty CPU schedulers busy: ~p", [Busy]),
        lists:all(fun({_, R}) -> R < 0.1 end, Busy)
    after
        erlang:system_flag(scheduler_wall_time, Old)
    end.

nif_built(Os) ->
    {Os, Mod} = lists:keyfind(Os, 1, uk_wasm2nif:modules()),
    Base = filename:join(code:priv_dir(unkernel_beam), atom_to_list(Mod)),
    filelib:is_regular(Base ++ ".so") andalso filelib:is_regular(Base ++ ".beam").

require_nif(Fun) ->
    require_boot(fun() ->
        case nif_built(linux) of
            true -> Fun();
            false -> {skip, "no compiled kernel: run make nif"}
        end
    end).

require_boot(Fun) ->
    Kernel = filename:join(code:priv_dir(unkernel_beam), "unkernel.wasm"),
    case {os:getenv("UNKERNEL_BOOT"), filelib:is_regular(Kernel)} of
        {"1", true} -> Fun();
        {"1", false} -> {fail, "UNKERNEL_BOOT=1 but no priv/unkernel.wasm: run make fetch"};
        _ -> {skip, "set UNKERNEL_BOOT=1 to boot the kernel"}
    end.
