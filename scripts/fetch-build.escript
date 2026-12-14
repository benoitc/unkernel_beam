#!/usr/bin/env escript
%% Fetch the prebuilt Linux kernel build of this release, when one was made
%% for this host: the kernel's compiled unit and its NIF (`backend => nif'),
%% so you need neither `make unit' nor `make nif'.
%%
%%     escript scripts/fetch-build.escript KERNEL_SHA256
%%     escript scripts/fetch-build.escript --name   # this host's file name
%%
%% The release workflow attaches one build per platform to the release
%% `v<vsn>' (`unkernel-linux-<platform>-otp<otp>.tar.gz', as `make
%% kernel-artifact' packs it). A build is used only when it is of the
%% pinned kernel, its hot list, this erlang_wasm and this OTP; otherwise, or
%% when there is none for this host, nothing changes and you build here as
%% before. A unit or NIF you built yourself is never replaced. What was
%% installed is recorded in `priv/unkernel.prebuilt'. `PREBUILT=0' skips
%% the fetch.
-mode(compile).

-define(RELEASES, "https://github.com/benoitc/unkernel_beam/releases/download/").
-define(MARKER, "priv/unkernel.prebuilt").
%% The unit, and the NIF, whose two files go together.
-define(GROUPS, [["priv/unkernel.wasm.unit"], ["priv/uk_linux_nif.so", "priv/uk_linux_nif.beam"]]).

main(["--name"]) ->
    platform() =/= none orelse halt(1),
    io:format("~s~n", [name()]),
    halt(0);
main([KernelSha]) ->
    os:getenv("PREBUILT") =:= "0" andalso skip("PREBUILT=0", []),
    Tag = "v" ++ app_vsn(),
    Otp = erlang:system_info(otp_release),
    platform() =/= none orelse skip("no prebuilt build for ~s",
                                    [erlang:system_info(system_architecture)]),
    Name = name(),
    Want = {Tag, Name, list_to_binary(KernelSha)},
    {Was, Ours} = installed(),
    %% A file is ours to write when it is missing, or came from a release
    %% and was not rebuilt here since; the NIF's two files only together.
    Unchanged = fun(P) -> case lists:keyfind(P, 1, Ours) of
                              {P, skipped} -> not filelib:is_regular(P);
                              Found -> all_match([Found])
                          end
                end,
    Free = fun(P) -> not filelib:is_regular(P) orelse Unchanged(P) end,
    Writable = lists:append([G || G <- ?GROUPS, lists:all(Free, G)]),
    Writable =:= [] andalso skip("the unit and the NIF were built here: kept", []),
    Was =:= Want andalso lists:all(Unchanged, Writable)
        andalso skip("~s of ~s: up to date", [Name, Tag]),
    {ok, _} = application:ensure_all_started([inets, ssl]),
    io:format("fetching ~s of ~s~n", [Name, Tag]),
    Tar = case http_get(?RELEASES ++ Tag ++ "/" ++ Name) of
              {ok, Bytes} -> Bytes;
              {error, 404} -> skip("~s has no ~s", [Tag, Name]);
              {error, Why} -> skip("~s: ~p", [Name, Why])
          end,
    {ok, Members} = erl_tar:extract({binary, Tar}, [compressed, memory]),
    check(Members, KernelSha, Otp, Name),
    %% erlang_wasm loads a unit only on the system architecture it was
    %% built on, which on macOS names the Darwin release: skip a unit that
    %% would not load here, and keep the NIF.
    Arch = erlang:system_info(system_architecture),
    Fits = fun("priv/unkernel.wasm.unit") ->
                   info(Members, "architecture") =:= Arch
                       orelse begin
                                  io:format("the unit was built for ~s, not ~s: "
                                            "make unit builds it here~n",
                                            [info(Members, "architecture"), Arch]),
                                  false
                              end;
              (_) -> true
           end,
    Wanted = [{P, B} || {P, B} <- Members, lists:member(P, Writable)],
    Installed = [{P, sha(B)} || {P, B} <- Wanted, Fits(P)],
    Skipped = [{P, skipped} || {P, _} <- Wanted, not lists:keymember(P, 1, Installed)],
    [ok = install(P, proplists:get_value(P, Members)) || {P, _} <- Installed],
    ok = file:write_file(?MARKER, io_lib:format("~p.~n~p.~n", [Want, Installed ++ Skipped])),
    io:format("installed ~s from ~s~n", [lists:join(", ", [P || {P, _} <- Installed]), Tag]),
    halt(0);
main(_) ->
    io:format(standard_error, "usage: fetch-build.escript KERNEL_SHA256 | --name~n", []),
    halt(2).

%% Every member as its SHA256SUMS says, of the pinned kernel and hot list,
%% for this erlang_wasm and OTP.
check(Members, KernelSha, Otp, Name) ->
    Get = fun(P) -> case lists:keyfind(P, 1, Members) of
                        {_, B} -> B;
                        false -> skip("~s has no ~s", [Name, P])
                    end
          end,
    Sums = [list_to_tuple(string:split(L, "  ")) ||
               L <- string:lexemes(binary_to_list(Get("SHA256SUMS")), "\n")],
    [sha(Get(P)) =:= list_to_binary(S) orelse skip("~s: ~s does not match its sum", [Name, P])
     || {S, P} <- Sums],
    sha(Get("priv/unkernel.wasm")) =:= list_to_binary(KernelSha)
        orelse skip("~s is of another kernel than the pinned one", [Name]),
    {ok, Hot} = file:read_file("priv/unkernel.hot"),
    Get("priv/unkernel.hot") =:= Hot
        orelse skip("~s was built for another priv/unkernel.hot", [Name]),
    Wasm = locked("wasm"),
    {info(Members, "erlang_wasm"), info(Members, "otp")} =:= {Wasm, Otp}
        orelse skip("~s was built for erlang_wasm ~s on OTP ~s, not ~s on OTP ~s",
                    [Name, info(Members, "erlang_wasm"), info(Members, "otp"), Wasm, Otp]).

%% A line of the build's BUILDINFO, as `key=value'.
info(Members, Key) ->
    {_, Bin} = lists:keyfind("BUILDINFO", 1, Members),
    Info = [list_to_tuple(string:split(L, "=")) || L <- string:lexemes(binary_to_list(Bin), "\n")],
    proplists:get_value(Key, Info, "?").

%% x86_64-linux-gnu, aarch64-linux-gnu or aarch64-darwin: the hosts the
%% release workflow builds on.
platform() ->
    Sys = erlang:system_info(system_architecture),
    [Arch | _] = string:split(Sys, "-"),
    Gnu = string:find(Sys, "-linux-gnu") =/= nomatch,
    Darwin = string:find(Sys, "-darwin") =/= nomatch,
    if
        Gnu, Arch =:= "x86_64" orelse Arch =:= "aarch64" -> Arch ++ "-linux-gnu";
        Darwin, Arch =:= "aarch64" -> "aarch64-darwin";
        true -> none
    end.

name() ->
    "unkernel-linux-" ++ platform() ++ "-otp" ++ erlang:system_info(otp_release) ++ ".tar.gz".

installed() ->
    case file:consult(?MARKER) of
        {ok, [Want, Files]} -> {Want, Files};
        _ -> {none, []}
    end.

all_match(Files) ->
    lists:all(fun(false) -> false;
                 ({Path, Sha}) ->
                      case file:read_file(Path) of
                          {ok, B} -> sha(B) =:= Sha;
                          _ -> false
                      end
              end, Files).

app_vsn() ->
    {ok, [{application, _, Props}]} = file:consult("src/unkernel_beam.app.src"),
    proplists:get_value(vsn, Props).

locked(Name) ->
    {ok, [{_, Deps} | _]} = file:consult("rebar.lock"),
    Bin = list_to_binary(Name),
    case lists:keyfind(Bin, 1, Deps) of
        {_, {pkg, _, Vsn}, _} -> binary_to_list(Vsn);
        _ -> "?"
    end.

install(Path, Bytes) ->
    Tmp = Path ++ ".part",
    ok = file:write_file(Tmp, Bytes),
    file:rename(Tmp, Path).

sha(Bytes) ->
    binary:encode_hex(crypto:hash(sha256, Bytes), lowercase).

http_get(Url) ->
    Ssl = [{verify, verify_peer}, {cacerts, public_key:cacerts_get()},
           {customize_hostname_check,
            [{match_fun, public_key:pkix_verify_hostname_match_fun(https)}]}],
    case httpc:request(get, {Url, []}, [{ssl, Ssl}, {autoredirect, true}],
                       [{body_format, binary}]) of
        {ok, {{_, 200, _}, _, Body}} -> {ok, Body};
        {ok, {{_, Code, _}, _, _}} -> {error, Code};
        {error, Why} -> {error, Why}
    end.

%% Never an error: without a prebuilt build you build here, as before.
skip(Fmt, Args) ->
    io:format("prebuilt build: " ++ Fmt ++ "~n", Args),
    halt(0).
