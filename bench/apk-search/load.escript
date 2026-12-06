#!/usr/bin/env escript
%% How long the kernel's compiled unit takes to load, in a fresh node.
%% Run from a worker stage. See README.md beside this file.
%%
%%     escript bench/apk-search/load.escript [words64|native]
-mode(compile).

main(Args) ->
    Kind = case Args of
               [] -> words64;
               [K] -> list_to_atom(K)
           end,
    ok = code:add_pathsa(filelib:wildcard("_build/default/lib/*/ebin") ++
                         filelib:wildcard("_build/default/checkouts/*/ebin")),
    {ok, _} = application:ensure_all_started(wasm),
    Path = uk_kernel:path(linux),
    {ok, _} = uk_kernel:load(Path),
    File = wasm_unit_file:name(Path, Kind),
    {Us, ok} = timer:tc(fun() -> wasm:preload(File) end),
    io:format("unit_load_ms=~.1f kind=~s bytes=~b~n",
              [Us / 1000, Kind, filelib:file_size(File)]).
