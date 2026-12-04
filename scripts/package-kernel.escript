#!/usr/bin/env escript
%% Package the same bytes whose digest and compilation request we check.
-mode(compile).
main(["--beam-linux", Source, Output]) ->
    Info = read(filename:join(Source, "BUILDINFO")),
    Extras = [{Name, read(filename:join(Source, Name))} ||
                 Name <- ["linux.config","0001-headless-worker.patch","LICENSE","THIRD-PARTY.md"]],
    package(Info, Extras, Output);
main([Version, Output]) ->
    Version = binary_to_list(string:trim(read("priv/unkernel.version"))),
    Info = ["unkernel=",Version,"\nsource=https://github.com/pithings/unkernel/tree/v",Version,"\n"],
    package(Info, [], Output).

package(SourceInfo, Extras, Output) ->
    [true = code:add_patha(E) || E <- filelib:wildcard("_build/default/lib/*/ebin")],
    {ok, _} = application:ensure_all_started(wasm),
    Kernel = read("priv/unkernel.wasm"),
    Unit = read("priv/unkernel.wasm.unit"),
    Hot = read("priv/unkernel.hot"),
    {ok, Vsn} = application:get_key(wasm, vsn),
    Runtime = list_to_binary(Vsn),
    Hash = crypto:hash(sha256, Kernel),
    Request = wasm_unit_file:request_digest(
        [I || L <- binary:split(Hot, <<"\n">>, [global]),
              {I, _} <- [string:to_integer(string:trim(L))], is_integer(I)]),
    {ok, #{hash := Hash, request := Request, quality := full, functions := [_|_],
           architecture := Arch, otp := OTP, version := Runtime}} = wasm_unit_file:decode(Unit),
    ok = wasm_jit:preload_unit(Unit, self()),
    Info = iolist_to_binary([SourceInfo,"erlang_wasm=",Runtime,
                             "\notp=",OTP,"\narchitecture=",Arch,"\n"]),
    Files = [{"priv/unkernel.wasm",Kernel}, {"priv/unkernel.wasm.unit",Unit},
             {"priv/unkernel.hot",Hot}, {"BUILDINFO",Info}, {"NOTICE",read("NOTICE")}] ++ Extras,
    Checks = iolist_to_binary([[binary:encode_hex(crypto:hash(sha256,B),lowercase),
                                "  ",Name,"\n"] || {Name,B} <- Files]),
    ok = filelib:ensure_dir(Output),
    Tmp = Output ++ "." ++ os:getpid() ++ ".part",
    try
        ok = erl_tar:create(Tmp, Files ++ [{"SHA256SUMS",Checks}], [compressed]),
        ok = file:rename(Tmp, Output)
    after
        file:delete(Tmp)
    end,
    io:format("~ts~s~n", [Info,Output]).

read(Path) ->
    {ok, Bytes} = file:read_file(Path),
    Bytes.
