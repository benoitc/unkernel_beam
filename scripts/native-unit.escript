#!/usr/bin/env escript
%% Build the Linux kernel's compiled unit for a guest memory of the `native'
%% kind, which a machine booted with `memory => native' loads:
%% `priv/unkernel.wasm.native.unit', from the same hot list as `make unit'.
%%
%%     escript scripts/native-unit.escript
%%
%% From the repository or a worker stage, after `rebar3 compile'. It does not
%% need erlang_wasm's memory library: the unit is Erlang code that calls it.
%% About two minutes and 7 GB of memory, as `make unit'.
-mode(compile).

main([]) ->
    %% A checkout of erlang_wasm is built under `checkouts', and must win.
    ok = code:add_pathsa(filelib:wildcard("_build/default/lib/*/ebin") ++
                         filelib:wildcard("_build/default/checkouts/*/ebin")),
    {ok, _} = application:ensure_all_started(wasm),
    Kernel = "priv/unkernel.wasm",
    {ok, H} = wasm:load_file(Kernel),
    {ok, Hot} = file:read_file("priv/unkernel.hot"),
    Fs = [binary_to_integer(L) || L <- binary:split(Hot, <<"\n">>, [global, trim_all])],
    {ok, Unit, #{compiled := Compiled, left_out := Left}} =
        wasm:precompile(H, #{functions => Fs, quality => full, memory => native}),
    File = wasm_unit_file:name(Kernel, native),
    ok = file:write_file(File, Unit),
    io:format("native-unit: ~s: functions compiled ~b, left out ~b; ~b bytes~n",
              [File, Compiled, Left, byte_size(Unit)]);
main(_) ->
    io:format(standard_error, "usage: escript scripts/native-unit.escript~n", []),
    halt(2).
