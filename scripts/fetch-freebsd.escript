#!/usr/bin/env escript
%% Fetch the FreeBSD kernel and its minimal image from the freebsd-unkernel
%% boot page, and check them against the pins in the Makefile.
%%
%%     escript scripts/fetch-freebsd.escript KERNEL_COMMIT UNKERNEL_COMMIT KERNEL_SHA256 IMAGE_SHA256
%%
%% The page, https://freebsd.deglitch.com/, names each file after the first
%% 16 hex digits of its SHA-256, and its build.json names the files of the
%% build it holds, the commit of stass/freebsd-src-wasm the kernel was built
%% from and the unkernel commit it links. When it holds the pinned build,
%% its commits must be the pinned ones. It keeps only that build: a file
%% that did not change since, often the kernel, is still fetched by name,
%% and a pinned file the page no longer has is refused with what the page
%% holds now. Check that build, then set the pins in the Makefile to it. The files become `priv/freebsd.wasm'
%% and `priv/freebsd-minimal.uzip' only once their SHA-256 checks out.
-mode(compile).

-define(PAGE, "https://freebsd.deglitch.com/").

main([KernelCommit, UnkernelCommit, KernelSha, ImageSha]) ->
    {ok, _} = application:ensure_all_started([inets, ssl]),
    Kernel = "kernel-" ++ string:slice(KernelSha, 0, 16) ++ ".wasm",
    Image = "minimal-" ++ string:slice(ImageSha, 0, 16) ++ ".uzip",
    {ok, Body} = http_get(?PAGE ++ "build.json"),
    Build = json:decode(Body),
    Files = maps:get(<<"files">>, Build, #{}),
    Built = maps:get(<<"built">>, Build, <<"at an unknown time">>),
    Pinned = {list_to_binary(Kernel), list_to_binary(Image)},
    case {maps:get(<<"kernel">>, Files, none), maps:get(<<"root">>, Files, none)} of
        Pinned ->
            [pinned(Key, Pin, Build, Built) || {Key, Pin} <- [{<<"kernel">>, KernelCommit},
                                                             {<<"unkernel">>, UnkernelCommit}]];
        _ ->
            io:format("the page holds another build, made ~s; fetching the pinned files by name~n",
                      [Built])
    end,
    fetch(Kernel, "priv/freebsd.wasm", KernelSha, Build, Built),
    fetch(Image, "priv/freebsd-minimal.uzip", ImageSha, Build, Built),
    halt(0);
main(_) ->
    fail("usage: fetch-freebsd.escript KERNEL_COMMIT UNKERNEL_COMMIT KERNEL_SHA256 IMAGE_SHA256", []).

pinned(Key, Pin, Build, Built) ->
    Want = list_to_binary(Pin),
    case maps:get(Key, Build, undefined) of
        Want ->
            ok;
        Other ->
            fail("the pinned files come from a build of ~s ~s, made ~s, not the pinned ~s",
                 [Key, Other, Built, Pin])
    end.

fetch(Name, Out, Sha, Build, Built) ->
    io:format("fetching ~s~n", [Name]),
    Bytes = case http_get(?PAGE ++ Name) of
                {ok, B} ->
                    B;
                {error, 404} ->
                    fail("the page no longer has ~s. It holds a build of the kernel ~s and "
                         "unkernel ~s, made ~s.~nCheck that build, then set the FREEBSD_* "
                         "pins in the Makefile to it.",
                         [Name, maps:get(<<"kernel">>, Build, unknown),
                          maps:get(<<"unkernel">>, Build, unknown), Built]);
                {error, Why} ->
                    fail("~s: ~p", [Name, Why])
            end,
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
        {ok, {{_, 200, _}, _, Body}} -> {ok, Body};
        {ok, {{_, Code, _}, _, _}} -> {error, Code};
        {error, Why} -> {error, Why}
    end.

fail(Fmt, Args) ->
    io:format(standard_error, "fetch-freebsd: " ++ Fmt ++ "~n", Args),
    halt(1).
