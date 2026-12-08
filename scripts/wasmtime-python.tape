# From the repository root, with VHS 2 and FFmpeg:
#   make all alpine
#   PYTHON_DISK=/absolute/path/to/recording-copy.img vhs scripts/wasmtime-python.tape
# Use a disposable copy of a stopped Alpine data image containing Python 3.
# To prepare it, run `make run BACKEND=wasmtime DISTRO=alpine NET=1 DATA=python.img`,
# then `sudo apk add python3` and `sync` in the guest. Quit with Ctrl-].
# The recording boots offline and reports guest wall time for the Python process.

Output "_build/unkernel-wasmtime-python.mp4"
Require make
Require erl
Require ffmpeg

Set Shell "bash"
Set Width 1360
Set Height 500
Set FontSize 24
Set Padding 32
Set Theme "Builtin Dark"
Set Framerate 24
Set TypingSpeed 28ms

Hide
Type@1ms 'test -s "$PYTHON_DISK" || exit 1; PS1="host $ "'
Enter
Type@1ms 'printf "\033[2J\033[H\033[1;36munkernel + Wasmtime\033[0m\nPython 3 on an offline Alpine guest\n\n"'
Enter
Wait+Line@5s /host \$\s*$/
Show
Sleep 1s
Type 'make -s run BACKEND=wasmtime DISTRO=alpine DATA="$PYTHON_DISK"'
Sleep 800ms
Enter
Hide
Wait+Screen@60s /Welcome to Alpine Linux .* on unkernel/
Type@1ms 'export PS1="alpine $ "'
Enter
Wait+Line@5s /alpine \$\s*$/
Type@1ms 'printf "\033[2J\033[H\033[1;36mAlpine guest on Wasmtime\033[0m\n\n"'
Enter
Wait+Line@5s /alpine \$\s*$/
Show
Type 'uname -sm'
Enter
Wait+Screen@5s /Linux aarch64/
Sleep 700ms
Type 'python3 --version'
Enter
Wait+Screen@5s /Python 3\.[0-9]+\.[0-9]+/
Sleep 700ms
Type `time -f '%e s wall time' python3 -c 'print(sum(n*n for n in range(10**5)))'`
Enter
Wait+Screen@15s /[0-9]+\.[0-9]+ s wall time/
Sleep 4s
Hide
Ctrl+]
Wait+Line@10s /host \$\s*$/
