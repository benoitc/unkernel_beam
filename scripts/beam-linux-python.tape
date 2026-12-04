# Run from the repository root with VHS 2 and FFmpeg.
# Set BEAM_LINUX_STAGE to the absolute worker stage containing priv/alpine.erofs.
# Each recording installs Python into a fresh temporary guest data disk.
Output docs/assets/beam-linux-python.gif
Output "_build/beam-linux-python.mp4"
Require erl
Set Shell "bash"
Set Width 1080
Set Height 680
Set FontSize 27
Set Padding 22
Set Theme "Builtin Dark"
Set Framerate 24
Set TypingSpeed 50ms

Hide
Type@1ms 'cd "$BEAM_LINUX_STAGE" && test -s priv/alpine.erofs && disk=$(mktemp -d)/python.img && export WASM_NIF=off'
Enter
Type@1ms 'boot_alpine() { erl -noshell -pa _build/default/lib/*/ebin -s unkernel_beam main distro=alpine "data=$disk" "$@"; }; PS1="host $ "; clear'
Enter
Wait+Line@10s /host \$/
Show
Type "boot_alpine net"
Enter
Hide
Wait+Screen@120s /Welcome to Alpine Linux/
Sleep 500ms
Type "export PS1='alpine $ '; clear"
Enter
Sleep 300ms
Show
Type "uname -rm"
Enter
Wait+Screen@15s /beam-linux\+ aarch64/
Sleep 1s
Type "sudo apk add python3"
Enter
Sleep 400ms
Hide
Wait+Screen@30m /OK: .* in [0-9]+ packages/
Wait+Line@30s /alpine \$\s*$/
Show
Sleep 1800ms
Type "python3 --version"
Enter
Wait+Screen@15s /Python 3\.[0-9]+\.[0-9]+/
Sleep 1300ms
Type "sync"
Enter
Wait+Line@30s /alpine \$\s*$/
Ctrl+]
Wait+Line@30s /host \$/
Type "boot_alpine   # same disk, offline"
Enter
Hide
Wait+Screen@120s /Welcome to Alpine Linux/
Sleep 500ms
Type "export PS1='alpine $ '; clear"
Enter
Sleep 300ms
Show
Type "uname -rm"
Enter
Wait+Screen@15s /beam-linux\+ aarch64/
Type "python3 --version"
Enter
Wait+Screen@15s /Python 3\.[0-9]+\.[0-9]+/
Type "python3 -c 'print(6 * 7)'"
Enter
Wait+Screen@15s /(?m)^42\s*$/
Sleep 3s
Hide
Ctrl+]
