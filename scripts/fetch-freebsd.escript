#!/usr/bin/env escript
%% Fetch the FreeBSD kernel and its minimal image from the freebsd-unkernel
%% boot page, and check them against the pins in the Makefile.
%%
%%     escript scripts/fetch-freebsd.escript KERNEL_COMMIT UNKERNEL_COMMIT KERNEL_SHA256 IMAGE_SHA256
%%
%% The page, https://stass.github.io/freebsd-unkernel/, is rebuilt on each
%% upstream deploy and keeps no versions. Its build.json names the commit of
%% stass/freebsd-src-wasm the kernel was built from and the unkernel commit
%% it links. A page that holds another build, or files with other hashes,
%% is refused with what changed: check the new build, then set the pins in
%% the Makefile to it. The files become `priv/freebsd.wasm' and
%% `priv/freebsd-minimal.uzip' only once they check out.
-mode(compile).

-define(PAGE, "https://stass.github.io/freebsd-unkernel/").

main([KernelCommit, UnkernelCommit, KernelSha, ImageSha]) ->
    {ok, _} = application:ensure_all_started([inets, ssl]),
    Build = json:decode(http_get(?PAGE ++ "build.json")),
    Built = maps:get(<<"built">>, Build, <<"at an unknown time">>),
    [pinned(Key, Pin, Build, Built) || {Key, Pin} <- [{<<"kernel">>, KernelCommit},
                                                     {<<"unkernel">>, UnkernelCommit}]],
    fetch("kernel.wasm", "priv/freebsd.wasm", KernelSha),
    fetch("minimal.uzip", "priv/freebsd-minimal.uzip", ImageSha),
    halt(0);
main(_) ->
    fail("usage: fetch-freebsd.escript KERNEL_COMMIT UNKERNEL_COMMIT KERNEL_SHA256 IMAGE_SHA256", []).

pinned(Key, Pin, Build, Built) ->
    Want = list_to_binary(Pin),
    case maps:get(Key, Build, undefined) of
        Want ->
            ok;
        Other ->
            fail("the page now holds a build of ~s ~s, made ~s, not the pinned ~s.~n"
                 "Check that build, then set the FREEBSD_* pins in the Makefile to it.",
                 [Key, Other, Built, Pin])
    end.

fetch(Name, Out, Sha) ->
    io:format("fetching ~s~n", [Name]),
    Bytes = http_get(?PAGE ++ Name),
    Hex = binary:encode_hex(crypto:hash(sha256, Bytes), lowercase),
    Hex =:= list_to_binary(Sha)
        orelse fail("~s: SHA-256 ~s, pinned ~s", [Name, Hex, Sha]),
    Tmp = Out ++ ".part",
    ok = file:write_file(Tmp, Bytes),
    ok = file:rename(Tmp, Out),
    io:format("~s: ~b MiB, SHA-256 checked~n", [Out, byte_size(Bytes) bsr 20]).

http_get(Url) ->
    Ssl = [{verify, verify_peer}, {cacerts, public_key:cacerts_get()},
           {customize_hostname_check,
            [{match_fun, public_key:pkix_verify_hostname_match_fun(https)}]}],
    case httpc:request(get, {Url, []}, [{ssl, Ssl}, {autoredirect, true}],
                       [{body_format, binary}]) of
        {ok, {{_, 200, _}, _, Body}} -> Body;
        {ok, {{_, Code, _}, _, _}} -> fail("~s: HTTP ~b", [Url, Code]);
        {error, Why} -> fail("~s: ~p", [Url, Why])
    end.

fail(Fmt, Args) ->
    io:format(standard_error, "fetch-freebsd: " ++ Fmt ++ "~n", Args),
    halt(1).
