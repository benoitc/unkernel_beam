#!/usr/bin/env escript
-mode(compile).
main([Mode, Share]) when Mode =:= "on"; Mode =:= "off" ->
    bench(Mode, Share, []);
main(["on", Share, Directory]) ->
    bench("on", Share, [Directory]);
main(_) ->
    io:format(standard_error, "usage: escript bench/crypto/run.escript on|off SHARE [CAPTURE_DIR (JIT on)]~n", []),
    halt(2).

bench(Mode, Share, Extra) ->
    ok = code:add_paths(filelib:wildcard("_build/default/lib/*/ebin")),
    case Extra of
        [] -> ok;
        [_] ->
            Source = filename:join(filename:dirname(escript:script_name()), "crypto_sample.erl"),
            {ok, crypto_sample, Binary} = compile:file(Source, [binary, report_errors, warnings_as_errors]),
            {module, crypto_sample} = code:load_binary(crypto_sample, Source, Binary)
    end,
    {ok, Vm} = unkernel_beam:boot(#{distro => alpine, memory_mib => 512, jit => Mode =:= "on"}),
    try
        run(Vm, "true", []),
        ok = unkernel_beam:mount(Vm, "/mnt/host", filename:absname(Share)),
        run(Vm, "sh", ["-c", "cp /mnt/host/crypto /tmp/crypto && chmod +x /tmp/crypto"]),
        lists:foreach(fun(Alg) -> measure(Vm, Alg, Extra) end, ["gcm", "sha256"])
    after unkernel_beam:stop(Vm) end.

measure(Vm, Alg, [Directory]) ->
    Output = crypto_sample:measure(Vm, Alg, Directory, fun() -> run(Vm, "/tmp/crypto", [Alg]) end),
    io:put_chars(Output);
measure(Vm, Alg, []) ->
    Start = erlang:monotonic_time(microsecond),
    Output = run(Vm, "/tmp/crypto", [Alg]),
    io:format("~s host_elapsed_ms=~.1f~n~ts", [Alg, (erlang:monotonic_time(microsecond) - Start)/1000, Output]).

run(Vm, Cmd, Args) ->
    case unkernel_beam:exec(Vm, Cmd, Args, #{user => 0, timeout => timer:minutes(15)}) of
        {ok, #{exit_code := 0, stdout := Output}} -> Output;
        Error -> error({Cmd, Error})
    end.
