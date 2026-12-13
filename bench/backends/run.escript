#!/usr/bin/env escript
%% The same guest work on `wasm', `wasmtime' and `nif'. See README.md beside
%% this file. Run from the repository root, one fresh node per run.
-mode(compile).

-define(LOOKUPS, 3).
-define(TICK_MS, 20).
-define(WORK, "seq 300000 | sha256sum").

main([Mode, B | Rest]) ->
    ok = code:add_pathsa(filelib:wildcard("_build/default/lib/*/ebin")),
    Backend = list_to_atom(B),
    lists:member(Backend, [wasm, wasmtime, nif]) orelse usage(),
    Load0 = load(),
    Peak = start_rss_sampler(),
    Line = run(Mode, Backend, Rest),
    io:format("backend=~s otp=~s load_start=~s load_end=~s ~s peak_rss_mib=~b~n",
              [Backend, erlang:system_info(otp_release), Load0, load(), Line, peak(Peak)]),
    halt(0);
main(_) ->
    usage().

usage() ->
    io:format(standard_error,
              "usage: run.escript boot BACKEND linux|freebsd~n"
              "       run.escript restore BACKEND~n"
              "       run.escript apk BACKEND INDEX~n"
              "       run.escript workers BACKEND N SECONDS~n", []),
    halt(2).

run("boot", Backend, [Os]) ->
    Kernel = list_to_atom(Os),
    T0 = now_ms(),
    {ok, Vm} = unkernel_beam:boot(#{backend => Backend, kernel => Kernel}),
    Booted = now_ms() - T0,
    {ok, #{stdout := Uname, exit_code := 0}} =
        unkernel_beam:exec(Vm, "uname", ["-s"], #{timeout => timer:minutes(20)}),
    First = now_ms() - T0,
    ok = unkernel_beam:stop(Vm),
    io_lib:format("mode=boot kernel=~s uname=~s boot_ms=~b first_command_ms=~b",
                  [Os, string:trim(Uname), Booted, First]);
run("restore", Backend, []) ->
    Snap = filename:join("_build", "bench-backends.snap"),
    %% The snapshot is saved on the same backend, in this node; the timed
    %% restore runs in a fresh one (`restore-from').
    {ok, Vm} = unkernel_beam:boot(#{backend => Backend}),
    unlink(Vm),
    {ok, #{exit_code := 0}} =
        unkernel_beam:exec(Vm, "true", [], #{timeout => timer:minutes(20)}),
    ok = unkernel_beam:snapshot(Vm, Snap, #{stop => true}),
    Out = os:cmd(io_lib:format("escript ~s restore-from ~s ~s", [escript:script_name(),
                                                                 Backend, Snap])),
    string:trim(lists:last(string:split(string:trim(Out), "\n", all)));
run("restore-from", Backend, [Snap]) ->
    T0 = now_ms(),
    {ok, Vm} = unkernel_beam:boot(#{backend => Backend, restore => Snap}),
    {ok, #{exit_code := 0}} = unkernel_beam:exec(Vm, "true", [], #{timeout => timer:minutes(5)}),
    First = now_ms() - T0,
    ok = unkernel_beam:stop(Vm),
    io:format("mode=restore snapshot_kib=~b first_command_ms=~b~n",
              [filelib:file_size(Snap) div 1024, First]),
    halt(0);
run("apk", Backend, [Index]) ->
    {ok, Bytes} = file:read_file(Index),
    T0 = now_ms(),
    {ok, Vm} = unkernel_beam:boot(#{backend => Backend, distro => alpine, memory_mib => 512}),
    {ok, #{exit_code := 0}} =
        unkernel_beam:exec(Vm, "true", [], #{timeout => timer:minutes(20)}),
    Ready = now_ms() - T0,
    {ok, #{exit_code := 0}} =
        unkernel_beam:exec(Vm, "sh", ["-c", "mkdir -p /tmp/repo/aarch64 && echo /tmp/repo > /tmp/repos && "
                                            "cat > /tmp/repo/aarch64/APKINDEX.tar.gz"],
                           #{input => Bytes, timeout => timer:minutes(5)}),
    Times = [begin
                 L0 = now_ms(),
                 {ok, #{exit_code := 0, stdout := Out}} =
                     unkernel_beam:exec(Vm, "apk", ["--repositories-file", "/tmp/repos",
                                                    "--no-network", "search", "-x", "python3"],
                                        #{timeout => timer:minutes(10)}),
                 {match, _} = re:run(Out, <<"^python3-">>, [multiline]),
                 now_ms() - L0
             end || _ <- lists:seq(1, ?LOOKUPS)],
    ok = unkernel_beam:stop(Vm),
    io_lib:format("mode=apk ready_ms=~b lookups_ms=~w", [Ready, Times]);
run("workers", Backend, [NStr, SecStr]) ->
    N = list_to_integer(NStr),
    Secs = list_to_integer(SecStr),
    Vms = [begin
               {ok, Vm} = unkernel_beam:boot(#{backend => Backend, memory_mib => 64}),
               Vm
           end || _ <- lists:seq(1, N)],
    _ = [{ok, #{exit_code := 0}} =
             unkernel_beam:exec(Vm, "true", [], #{timeout => timer:minutes(20)}) || Vm <- Vms],
    Ticker = spawn_link(fun() -> ticker([]) end),
    Self = self(),
    Deadline = now_ms() + Secs * 1000,
    _ = [spawn_link(fun() -> Self ! {done, worker(Vm, Deadline, [])} end) || Vm <- Vms],
    Jobs = lists:append([receive {done, J} -> J end || _ <- Vms]),
    Ticker ! {stop, self()},
    Late = receive {late, L} -> lists:sort(L) end,
    _ = [unkernel_beam:stop(Vm) || Vm <- Vms],
    Sorted = lists:sort(Jobs),
    io_lib:format("mode=workers workers=~b seconds=~b jobs_per_min=~.2f median_job_ms=~b "
                  "timer_late_ms_p50=~.2f p99=~.2f max=~.2f",
                  [N, Secs, length(Jobs) * 60 / Secs, pct(Sorted, 50),
                   pct(Late, 50) / 1000, pct(Late, 99) / 1000, lists:last(Late) / 1000]).

worker(Vm, Deadline, Acc) ->
    case now_ms() < Deadline of
        false ->
            Acc;
        true ->
            T0 = now_ms(),
            {ok, #{exit_code := 0}} =
                unkernel_beam:exec(Vm, "sh", ["-c", ?WORK], #{timeout => timer:minutes(10)}),
            worker(Vm, Deadline, [now_ms() - T0 | Acc])
    end.

%% How late, in microseconds, a process asking to sleep 20 ms wakes.
ticker(Acc) ->
    T0 = erlang:monotonic_time(microsecond),
    receive
        {stop, From} -> From ! {late, Acc}
    after ?TICK_MS ->
        Late = erlang:monotonic_time(microsecond) - T0 - ?TICK_MS * 1000,
        ticker([max(0, Late) | Acc])
    end.

pct([], _) -> 0;
pct(Sorted, P) -> lists:nth(max(1, (length(Sorted) * P + 99) div 100), Sorted).

start_rss_sampler() ->
    Self = self(),
    Pid = spawn(fun() -> rss_loop(Self, 0) end),
    Pid.

rss_loop(Owner, Max) ->
    receive
        {peak, From} -> From ! {peak, max(Max, rss())}
    after 250 ->
        rss_loop(Owner, max(Max, rss()))
    end.

peak(Pid) ->
    Pid ! {peak, self()},
    receive {peak, KiB} -> KiB div 1024 end.

rss() ->
    list_to_integer(string:trim(os:cmd("ps -o rss= -p " ++ os:getpid()))).

load() -> string:trim(os:cmd("uptime | sed 's/.*load average[s]*: //' | tr -d ','")).

now_ms() -> erlang:monotonic_time(millisecond).
