#!/usr/bin/env escript
%% Snapshots, shown step by step: boot a machine, give it some state, save
%% it to a file, start a new machine from the file and look at what it kept.
%%
%%     escript scripts/snapshot-demo.escript [DIR]
%%
%% Run from the repository root after `make' (and `make unit' for the
%% compiled boot). DIR holds the snapshot and the shared host directory,
%% /tmp/unkernel-demo unless given. The last line says how to open the
%% restored machine's console. `scripts/snapshot-demo.tape' records it.
-mode(compile).

main(Args) ->
    Dir = case Args of
              [D] -> D;
              [] -> "/tmp/unkernel-demo"
          end,
    ok = code:add_pathsa(filelib:wildcard("_build/default/lib/*/ebin")),
    {ok, _} = application:ensure_all_started(unkernel_beam),
    Snap = filename:join(Dir, "demo.snap"),
    Share = filename:join(Dir, "share"),
    ok = filelib:ensure_path(Share),
    ok = file:write_file(filename:join(Share, "hello.txt"), "a file on the host\n"),
    _ = file:delete(Snap),

    title("Save a running machine, start a new one from the file"),

    step(1, "Boot a machine"),
    {Boot, Vm} = timed(fun() -> ready(unkernel_beam:boot(#{})) end),
    result("ready in ~.1f s", [Boot]),

    step(2, "Give it some state"),
    run(Vm, "echo hello from before > /tmp/note"),
    run(Vm, "while :; do date +%T > /tmp/clock; sleep 1; done &",
        "setsid sh -c 'while :; do date +%T > /tmp/clock; sleep 1; done' "
        "</dev/null >/dev/null 2>&1 &"),
    ok = unkernel_beam:mount(Vm, "/mnt/host", Share),
    code("unkernel_beam:mount(Vm, \"/mnt/host\", \"~s\")", [Share]),
    timer:sleep(1500),

    step(3, "Save it to a file, stopping it"),
    code("unkernel_beam:snapshot(Vm, \"~s\", #{stop => true})", [Snap]),
    {Save, ok} = timed(fun() -> unkernel_beam:snapshot(Vm, Snap, #{stop => true}) end),
    result("saved in ~.1f s, ~.1f MB", [Save, filelib:file_size(Snap) / 1.0e6]),

    step(4, "Start a new machine from the file"),
    code("unkernel_beam:boot(#{restore => \"~s\"})", [Snap]),
    {Restore, Vm2} = timed(fun() -> ready(unkernel_beam:boot(#{restore => Snap})) end),
    result("ready in ~.1f s, against ~.1f s for the boot", [Restore, Boot]),

    step(5, "It takes up where the first one was"),
    show(Vm2, "cat /tmp/note"),
    show(Vm2, "cat /tmp/clock"),
    timer:sleep(2000),
    show(Vm2, "cat /tmp/clock"),
    show(Vm2, "cat /mnt/host/hello.txt"),
    ok = unkernel_beam:stop(Vm2),

    io:format("~n~sIts console:~s make run RESTORE=~s~n~n", [bold(), reset(), Snap]).

%% Booted or restored, a machine is ready when its first program answers.
ready({ok, Vm}) ->
    {ok, #{exit_code := 0}} = unkernel_beam:exec(Vm, "true", [], #{timeout => 600000}),
    Vm.

timed(F) ->
    {Us, R} = timer:tc(F),
    {Us / 1.0e6, R}.

run(Vm, Cmd) -> run(Vm, Cmd, Cmd).

%% `Shown' is what the guest runs, as a reader would type it; `Cmd' what
%% this script runs, which may detach it from the session.
run(Vm, Shown, Cmd) ->
    io:format("   ~s$~s ~s~n", [dim(), reset(), Shown]),
    {ok, #{exit_code := 0}} = unkernel_beam:exec(Vm, "sh", ["-c", Cmd]),
    ok.

show(Vm, Cmd) ->
    {ok, #{stdout := Out}} = unkernel_beam:exec(Vm, "sh", ["-c", Cmd]),
    io:format("   ~s$~s ~-26s ~s~s~s~n", [dim(), reset(), Cmd, green(), string:trim(Out), reset()]).

title(Text) -> io:format("~n~s~s~s~n", [bold(), Text, reset()]).
step(N, Text) -> io:format("~n~s~b. ~s~s~n", [bold(), N, Text, reset()]).
code(Fmt, Args) -> io:format("   ~s~s~s~n", [cyan(), io_lib:format(Fmt, Args), reset()]).
result(Fmt, Args) -> io:format("   ~s~s~s~n", [green(), io_lib:format(Fmt, Args), reset()]).

bold() -> "\e[1m".
dim() -> "\e[2m".
cyan() -> "\e[36m".
green() -> "\e[32m".
reset() -> "\e[0m".
