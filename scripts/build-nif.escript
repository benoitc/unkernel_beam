#!/usr/bin/env escript
%% Compile a kernel to C with wasm2nif and build it as a NIF, for
%% `backend => nif': `priv/unkernel.wasm' becomes `priv/uk_linux_nif.{beam,so}'
%% and `priv/freebsd.wasm' becomes `priv/uk_freebsd_nif.{beam,so}'.
%%
%%   escript scripts/build-nif.escript linux|freebsd
%%
%% `make nif' builds wasm2nif first, in a project of its own
%% (`scripts/nif'), whose libraries this script puts on its code path. A
%% stamp beside the `.so' records what the build was made from: the kernel's
%% SHA-256, the options, wasm2nif's version, the runtime and the compiler
%% settings. When they all match and both files are as the stamp says, the
%% build is skipped. `WASM2NIF_SANITIZE=undefined|address' builds the C with
%% that sanitizer.
-mode(compile).

-define(TOOL, "_build/nif-tool/default/lib/*/ebin").

main([Os]) when Os =:= "linux"; Os =:= "freebsd" ->
    ok = code:add_pathsa(filelib:wildcard(?TOOL)),
    case code:ensure_loaded(wasm2nif) of
        {module, _} -> ok;
        _ -> fail("wasm2nif is not built: run `make nif-tool' first", [])
    end,
    {Wasm, Mod, Shards} = target(Os),
    filelib:is_regular(Wasm) orelse fail("~s is missing: run `make ~s' first",
                                         [Wasm, case Os of "linux" -> "fetch"; _ -> "freebsd" end]),
    build(Wasm, Mod, Shards);
main(_) ->
    io:format(standard_error, "usage: build-nif.escript linux|freebsd~n", []),
    halt(2).

target("linux") -> {"priv/unkernel.wasm", uk_linux_nif, 32};
target("freebsd") -> {"priv/freebsd.wasm", uk_freebsd_nif, 16}.

build(Wasm, Mod, Shards) ->
    Name = atom_to_list(Mod),
    Work = filename:join("_build/nif", Name),
    So = filename:join("priv", Name ++ ".so"),
    Beam = filename:join("priv", Name ++ ".beam"),
    Stamp = filename:join("priv", Name ++ ".w2n.stamp"),
    {ok, Bin} = file:read_file(Wasm),
    Opts = #{out_dir => Work, c_dir => filename:join(Work, "c"), so_dir => Work,
             shards => Shards, fibers => true, erlang_imports => all, wasi => false,
             cc_timeout => 1800000, build_beam => true},
    Key = key(Bin, Opts),
    case {up_to_date(Stamp, Key, So, Beam), prebuilt(Bin, So, Beam)} of
        {true, _} ->
            io:format("~s: up to date~n", [Name]);
        {false, {true, Tag}} ->
            io:format("~s: up to date, from the ~s release (PREBUILT=0 builds it here)~n",
                      [Name, Tag]);
        {false, false} ->
            io:format("~s: compiling ~s (~b MB) to C in ~b shards~n",
                      [Name, Wasm, byte_size(Bin) bsr 20, Shards]),
            T0 = erlang:monotonic_time(millisecond),
            case wasm2nif:compile_file(Wasm, Mod, Opts) of
                {ok, #{so := WorkSo, beam := WorkBeam}} ->
                    ok = install(WorkSo, So),
                    ok = install(WorkBeam, Beam),
                    ok = write_stamp(Stamp, Key, So, Beam),
                    io:format("~s: built ~s and ~s in ~.1f s~n",
                              [Name, Beam, So,
                               (erlang:monotonic_time(millisecond) - T0) / 1000]);
                {error, Why} ->
                    fail("~s: ~P", [Name, Why, 40])
            end
    end.

key(Bin, Opts) ->
    _ = application:load(wasm2nif),
    {ok, Vsn} = application:get_key(wasm2nif, vsn),
    Env = [os:getenv(V) || V <- ["CC", "CFLAGS", "WASM2NIF_SANITIZE"]],
    hex(crypto:hash(sha256, term_to_binary(
                              {crypto:hash(sha256, Bin), maps:to_list(Opts), Vsn,
                               erlang:system_info(otp_release), erlang:system_info(version),
                               erlang:system_info(system_architecture), Env}))).

up_to_date(Stamp, Key, So, Beam) ->
    case file:consult(Stamp) of
        {ok, [{Key, SoSha, BeamSha}]} -> file_sha(So) =:= SoSha andalso file_sha(Beam) =:= BeamSha;
        _ -> false
    end.

%% A NIF that `make fetch' installed from a release (`priv/unkernel.prebuilt'),
%% of this kernel and not changed since.
prebuilt(Bin, So, Beam) ->
    Kernel = list_to_binary(hex(crypto:hash(sha256, Bin))),
    Ours = fun(Files, P) -> lists:keyfind(P, 1, Files) =:= {P, sha_bin(P)} end,
    case {os:getenv("PREBUILT"), file:consult("priv/unkernel.prebuilt")} of
        {"0", _} -> false;
        {_, {ok, [{Tag, _, Kernel}, Files]}} ->
            Ours(Files, So) andalso Ours(Files, Beam) andalso {true, Tag};
        _ -> false
    end.

sha_bin(Path) ->
    case file_sha(Path) of
        missing -> missing;
        Hex -> list_to_binary(Hex)
    end.

write_stamp(Stamp, Key, So, Beam) ->
    file:write_file(Stamp, io_lib:format("~p.~n", [{Key, file_sha(So), file_sha(Beam)}])).

file_sha(Path) ->
    case file:read_file(Path) of
        {ok, B} -> hex(crypto:hash(sha256, B));
        {error, _} -> missing
    end.

%% A new file under a temporary name, then renamed over the old one: a node
%% that has the old `.so' mapped keeps it, and nothing half-written is ever
%% at the final path.
install(From, To) ->
    Tmp = To ++ ".tmp",
    {ok, _} = file:copy(From, Tmp),
    file:rename(Tmp, To).

hex(B) -> binary_to_list(binary:encode_hex(B, lowercase)).

fail(Fmt, Args) ->
    io:format(standard_error, Fmt ++ "~n", Args),
    halt(1).
