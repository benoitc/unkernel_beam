-module(uk_backend_SUITE).
-moduledoc """
Backend selection (`wasm` vs `wasmtime`), error paths, and snapshot portability
between backends.
""".

-include_lib("common_test/include/ct.hrl").

-export([all/0, suite/0]).
-export([resolve_and_refusals/1, wasmtime_boot_and_prewarm/1,
         cross_backend_snapshot_and_restore/1]).

suite() -> [{timetrap, {minutes, 10}}].

all() ->
    [resolve_and_refusals, wasmtime_boot_and_prewarm,
     cross_backend_snapshot_and_restore].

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
        {error, {backend, bogus}} = uk_backend:resolve(#{backend => bogus}),
        {error, {backend, bogus}} = unkernel_beam:boot(#{backend => bogus}),
        {error, {backend, bogus}} = unkernel_beam:prewarm(linux, #{backend => bogus}),
        {error, {jit, unsupported_on_wasmtime}} =
            unkernel_beam:boot(#{backend => wasmtime, jit => true}),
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

require_boot(Fun) ->
    Kernel = filename:join(code:priv_dir(unkernel_beam), "unkernel.wasm"),
    case {os:getenv("UNKERNEL_BOOT"), filelib:is_regular(Kernel)} of
        {"1", true} -> Fun();
        {"1", false} -> {fail, "UNKERNEL_BOOT=1 but no priv/unkernel.wasm: run make fetch"};
        _ -> {skip, "set UNKERNEL_BOOT=1 to boot the kernel"}
    end.
