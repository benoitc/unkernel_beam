# The kernel is GPL-2.0 and somebody else's build, so it is fetched, not
# committed. This is the npm package the unkernel CLI ships; only its
# `dist/unkernel.wasm' is kept.
UNKERNEL_VERSION = 0.3.0-261130-3ef745b
UNKERNEL_SHA256 = a0a4efd7c0d321fab7fb1d287659550586fc7aad0cd41c645fe0e3f090ba12ab

# The FreeBSD kernel and its minimal image, from the boot page of
# stass/freebsd-unkernel: a build of stass/freebsd-src-wasm at
# FREEBSD_KERNEL_COMMIT, linking unkernel at FREEBSD_UNKERNEL_COMMIT. The
# deployment commit identifies the published files. Both files are checked
# against their SHA-256. GPL too: fetched, not committed.
FREEBSD_DEPLOYMENT = 7d7fcf3b994f00281bb1008805eeb6db398e1058
FREEBSD_KERNEL_COMMIT = 005767e422da91a0f05ef0bd3cf4f3a42d36e99c
FREEBSD_UNKERNEL_COMMIT = b1f375d7a173a2a6d2bbc1903a6c8cfa72b914f4
FREEBSD_KERNEL_SHA256 = 9c1e64d7ec7cb2bfc111bee38108bc0d9b84c0622b9a37dbba4e5d666374b5d8
FREEBSD_IMAGE_SHA256 = 7e0c48364a4edbc4a3fa70087f677f6ee47b37d907b5643e0985f6b451b32d18
FREEBSD_PINS = $(FREEBSD_KERNEL_COMMIT) $(FREEBSD_UNKERNEL_COMMIT) \
               $(FREEBSD_KERNEL_SHA256) $(FREEBSD_IMAGE_SHA256) $(FREEBSD_DEPLOYMENT)

.PHONY: all fetch unit native-unit kernel-artifact hot alpine debian freebsd run tcp shell test boot-test docs pages clean distclean FORCE

all: priv/unkernel.wasm
	rebar3 compile

fetch: priv/unkernel.wasm

# Verify cached and downloaded bytes before any build uses the kernel.
priv/unkernel.wasm: priv/unkernel.version FORCE
	node scripts/fetch-kernel.mjs "$(UNKERNEL_VERSION)" "$(UNKERNEL_SHA256)" "$@"

priv/unkernel.version: FORCE
	@echo '$(UNKERNEL_VERSION)' | cmp -s - $@ || echo '$(UNKERNEL_VERSION)' > $@

# The kernel's compiled code, built ahead of time from the functions a boot to
# the prompt spends its time in (`priv/unkernel.hot'), which `uk_vm' loads
# while it starts the kernel. A few minutes and 7 GB of memory; without it
# the kernel boots interpreted. A unit fits one erlang_wasm
# release, so the script runs again when `rebar.lock' changes and builds the
# unit again if it was made for another release: the new release would refuse
# the old one at boot and the kernel would boot interpreted, without an error.
# The FreeBSD kernel's unit is built too once `make freebsd' fetched it.
unit: all priv/unkernel.wasm.unit $(if $(wildcard priv/freebsd.wasm),priv/freebsd.wasm.unit)

# The Linux kernel's unit for a guest memory of the native kind, which a
# machine booted with MEMORY=native (`memory => native') loads. Built only
# when asked for: a machine that does not ask never reads it.
native-unit: all priv/unkernel.wasm.native.unit

priv/unkernel.wasm.native.unit: priv/unkernel.wasm priv/unkernel.hot rebar.lock scripts/native-unit.escript
	escript scripts/native-unit.escript

# Hand off a verified kernel and a compiled unit for this host and OTP.
KERNEL_ARTIFACT ?= _build/kernel-artifacts/linux.tar.gz
kernel-artifact: all
	escript _build/default/lib/wasm/scripts/wasm-units.escript _build/default/lib/unkernel_beam
	escript scripts/package-kernel.escript "$(UNKERNEL_VERSION)" "$(KERNEL_ARTIFACT)"

priv/unkernel.wasm.unit: priv/unkernel.wasm priv/unkernel.hot rebar.lock
	escript _build/default/lib/wasm/scripts/wasm-units.escript _build/default/lib/unkernel_beam

priv/freebsd.wasm.unit: priv/freebsd.wasm priv/freebsd.hot rebar.lock
	escript _build/default/lib/wasm/scripts/wasm-units.escript _build/default/lib/unkernel_beam

# Writes `priv/unkernel.hot' again from boots of this kernel, about seven
# minutes, or with KERNEL=freebsd `priv/freebsd.hot'. A function index
# belongs to one kernel build, so run it when UNKERNEL_VERSION or the
# FreeBSD pins change, and commit the list with them.
hot: all
	escript scripts/hot-functions.escript $(or $(KERNEL),linux)

# Fetched again when a pin changes, as the Linux kernel is.
freebsd: priv/freebsd-minimal.uzip

priv/freebsd.wasm: priv/freebsd.version
	escript scripts/fetch-freebsd.escript $(FREEBSD_PINS)

priv/freebsd-minimal.uzip: priv/freebsd.wasm

priv/freebsd.version: FORCE
	@echo '$(FREEBSD_PINS)' | cmp -s - $@ || echo '$(FREEBSD_PINS)' > $@

# The distro images of the unkernel release that goes with the kernel,
# checked against the release's index: Alpine (4 MB) and Debian (78 MB).
alpine debian: %: priv/%.erofs

priv/%.erofs: priv/unkernel.version
	escript scripts/fetch-distro.escript $(UNKERNEL_VERSION) $*

# Boots the kernel with its console on this terminal. Ctrl-] quits.
# BACKEND=wasm (default) or wasmtime picks the WebAssembly runtime,
# KERNEL=freebsd boots FreeBSD instead of Linux, DISTRO=alpine or debian
# boots that distro instead of the base shell, DATA=PATH keeps its changes
# on a data disk there, NET=1 gives the guest a network, and RESTORE=FILE
# starts from a snapshot instead.
run: all $(if $(DISTRO),priv/$(DISTRO).erofs) $(if $(filter freebsd,$(KERNEL)),priv/freebsd-minimal.uzip)
	erl -noshell -pa _build/default/lib/*/ebin -s unkernel_beam main \
	    $(if $(BACKEND),backend=$(BACKEND)) $(if $(KERNEL),kernel=$(KERNEL)) \
	    $(if $(DISTRO),distro=$(DISTRO)) $(if $(DATA),data=$(DATA)) $(if $(NET),net) \
	    $(if $(JIT),jit=$(JIT)) $(if $(MEMORY_MIB),memory_mib=$(MEMORY_MIB)) \
	    $(if $(MEMORY),memory=$(MEMORY)) \
	    $(if $(RESTORE),restore=$(RESTORE))

# The same, with the console on a TCP port instead:
#   socat -,raw,echo=0 TCP:127.0.0.1:2323
tcp: all
	erl -noshell -pa _build/default/lib/*/ebin -s unkernel_beam main_tcp

# An Erlang shell with everything loaded, to drive a machine by hand:
#   {ok, Vm} = unkernel_beam:boot(#{}).
shell: all
	erl -pa _build/default/lib/*/ebin

test:
	rebar3 ct

# Boots the kernel: a few minutes.
boot-test: priv/unkernel.wasm
	UNKERNEL_BOOT=1 rebar3 ct --suite uk_boot_SUITE

docs:
	rebar3 ex_doc

# Assemble the GitHub Pages artifact, including the generated API docs.
pages:
	mkdir -p _build/pages/assets
	cp docs/.nojekyll docs/index.html docs/site.css docs/site.js _build/pages/
	cp docs/assets/theme.css docs/assets/terminal.svg docs/assets/wasmtime-python-poster.jpg \
	    docs/assets/unkernel-wasmtime-python-setup.mp4 \
	    docs/assets/unkernel-wasmtime-python.mp4 _build/pages/assets/
	rebar3 ex_doc -f html -n https://benoitc.github.io/unkernel_beam/docs \
	    -o "$(CURDIR)/_build/pages/docs"
	cp docs/ex_doc_config.js _build/pages/docs/docs_config.js

clean:
	rebar3 clean

distclean: clean
	rm -f priv/unkernel.wasm priv/unkernel.version priv/*.erofs \
	    priv/freebsd.wasm priv/freebsd.version priv/freebsd-minimal.uzip

# Source build of the maintained headless kernel. See kernel/beam-linux/README.md.
.PHONY: beam-linux
beam-linux:
	bash kernel/beam-linux/build.sh

# Package the beam-linux Wasm for this OTP/runtime. Accept a downloaded artifact
# on macOS and FreeBSD as well as a local build on Linux.
BEAM_LINUX_DIR ?=
.PHONY: beam-linux-worker
beam-linux-worker:
	bash kernel/beam-linux/worker.sh "$(BEAM_LINUX_DIR)" "$(UNKERNEL_VERSION)"
