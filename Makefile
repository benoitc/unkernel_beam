# The kernel is GPL-2.0 and somebody else's build, so it is fetched, not
# committed. This is the npm package the unkernel CLI ships; only its
# `dist/unkernel.wasm' is kept.
UNKERNEL_VERSION = 0.3.0-261211-8c60aa6
UNKERNEL_SHA256 = 462be42ae29e3b0797dbb49fd55bf1a092d8b7f31c4dcd781c42038edd52d61b

# The FreeBSD kernel and its minimal image, from the boot page of
# stass/freebsd-unkernel: a build of stass/freebsd-src-wasm at
# FREEBSD_KERNEL_COMMIT, linking unkernel at FREEBSD_UNKERNEL_COMMIT. The
# deployment commit identifies the published files. Both files are checked
# against their SHA-256. GPL too: fetched, not committed.
FREEBSD_DEPLOYMENT = aeefa9a91f3fbfe03987f5c9c4a066e1ed254bdf
FREEBSD_KERNEL_COMMIT = 6fb6d50001b9277b0c624280dc450146793fcc90
FREEBSD_UNKERNEL_COMMIT = a9cca32ff088987c996c231603108bc7d6dbad4d
FREEBSD_KERNEL_SHA256 = 47269b8784341b764df49efb7e4571ecfd7abcd63d2b7f7afd45688e90ae32d7
FREEBSD_IMAGE_SHA256 = 960d15ddef7d8a6637e75de40ab3aff6d24527a6fbd2f98d8d62046ce5b033f3
FREEBSD_PINS = $(FREEBSD_KERNEL_COMMIT) $(FREEBSD_UNKERNEL_COMMIT) \
               $(FREEBSD_KERNEL_SHA256) $(FREEBSD_IMAGE_SHA256) $(FREEBSD_DEPLOYMENT)

.PHONY: web-shell
.PHONY: all fetch unit native-unit nif nif-linux nif-freebsd nif-tool kernel-artifact hot alpine debian freebsd run tcp shell test boot-test docs pages clean distclean FORCE

all: priv/unkernel.wasm
	rebar3 compile

# Also the prebuilt unit and NIF of this release, when one was built for
# this host, this OTP and the pinned kernel: then neither `make unit' nor
# `make nif' has anything to do. PREBUILT=0 fetches the kernel only.
fetch: priv/unkernel.wasm
	escript scripts/fetch-build.escript "$(UNKERNEL_SHA256)"

# Verify cached and downloaded bytes before any build uses the kernel.
priv/unkernel.wasm: priv/unkernel.version FORCE
	node scripts/fetch-kernel.mjs "$(UNKERNEL_VERSION)" "$(UNKERNEL_SHA256)" "$@"

priv/unkernel.version: FORCE
	@echo '$(UNKERNEL_VERSION)' | cmp -s - $@ || echo '$(UNKERNEL_VERSION)' > $@

# The kernel's compiled code, built ahead of time from the functions a boot to
# the prompt spends its time in (`priv/unkernel.hot'), which `uk_vm' loads
# while it starts the kernel. About two minutes and 3.5 GB of memory; without it
# the kernel boots interpreted. A unit fits one erlang_wasm
# release. The build script checks each unit against the installed runtime,
# the kernel and its hot list before deciding whether to reuse or rebuild it.
# The FreeBSD kernel's unit is built too once `make freebsd' fetched it.
UNIT_FREEBSD = $(if $(wildcard priv/freebsd.wasm)$(filter freebsd priv/freebsd.wasm.unit,$(MAKECMDGOALS)),priv/freebsd.wasm)
unit: all $(UNIT_FREEBSD)
	@node scripts/build-units.mjs _build/default/lib/unkernel_beam

# The builder handles all declared units in one run so their slots agree.
priv/unkernel.wasm.unit priv/freebsd.wasm.unit: unit

# The Linux kernel's unit for a guest memory of the native kind, which a
# machine booted with MEMORY=native (`memory => native') loads. Built only
# when asked for: a machine that does not ask never reads it.
native-unit: all priv/unkernel.wasm.native.unit

priv/unkernel.wasm.native.unit: priv/unkernel.wasm priv/unkernel.hot rebar.lock scripts/native-unit.escript
	escript scripts/native-unit.escript

# The kernel compiled to C by wasm2nif and built as a NIF, for
# `backend => nif' (BACKEND=nif): `priv/uk_linux_nif.{beam,so}', or with
# nif-freebsd `priv/uk_freebsd_nif.{beam,so}'. Needs a C compiler and about
# a minute; a stamp skips the build when nothing it depends on changed. Only
# built when asked for: `rebar3 compile' never needs it. wasm2nif is built
# in a project of its own, as it runs at build time only.
nif nif-linux: all nif-tool
	escript scripts/build-nif.escript linux

nif-freebsd: all priv/freebsd.wasm nif-tool
	escript scripts/build-nif.escript freebsd

nif-tool:
	cd scripts/nif && REBAR_BASE_DIR="$(CURDIR)/_build/nif-tool" rebar3 compile

# Hand off a verified kernel and a compiled unit for this host and OTP.
KERNEL_ARTIFACT ?= _build/kernel-artifacts/linux.tar.gz
kernel-artifact: all
	escript _build/default/lib/wasm/scripts/wasm-units.escript _build/default/lib/unkernel_beam
	escript scripts/package-kernel.escript "$(UNKERNEL_VERSION)" "$(KERNEL_ARTIFACT)"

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
# BACKEND=wasm (default), wasmtime or nif picks the WebAssembly runtime (nif
# builds the compiled kernel first when it is missing or out of date),
# KERNEL=freebsd boots FreeBSD instead of Linux, DISTRO=alpine or debian
# boots that distro instead of the base shell, DATA=PATH keeps its changes
# on a data disk there, NET=1 gives the guest a network, and RESTORE=FILE
# starts from a snapshot instead.
# Ctrl-C goes to the guest's programs; +Bi makes the node ignore SIGINT too,
# so the key never stops it, even on a terminal whose keys stay on.
run: all $(if $(DISTRO),priv/$(DISTRO).erofs) $(if $(filter freebsd,$(KERNEL)),priv/freebsd-minimal.uzip) \
     $(if $(filter nif,$(BACKEND)),nif-$(or $(KERNEL),linux))
	erl +Bi -noshell -pa _build/default/lib/*/ebin -s unkernel_beam main \
	    $(if $(BACKEND),backend=$(BACKEND)) $(if $(KERNEL),kernel=$(KERNEL)) \
	    $(if $(DISTRO),distro=$(DISTRO)) $(if $(DATA),data=$(DATA)) $(if $(NET),net) \
	    $(if $(JIT),jit=$(JIT)) $(if $(MEMORY_MIB),memory_mib=$(MEMORY_MIB)) \
	    $(if $(MEMORY),memory=$(MEMORY)) \
	    $(if $(RESTORE),restore=$(RESTORE))

# A guest shell in a web browser, the example in docs/web-shell.md:
# http://127.0.0.1:8722/ unless PORT says otherwise, with BACKEND, DISTRO,
# DATA=PATH and NET=1 as for run. Ctrl-C stops it.
web-shell: all $(if $(DISTRO),priv/$(DISTRO).erofs) $(if $(filter nif,$(BACKEND)),nif)
	rebar3 as examples compile
	erl +Bd -noshell -pa _build/examples/lib/*/ebin _build/examples/lib/unkernel_beam/examples/web_shell \
	    -s uk_web_shell main $(if $(PORT),port=$(PORT)) $(if $(BACKEND),backend=$(BACKEND)) \
	    $(if $(DISTRO),distro=$(DISTRO)) $(if $(DATA),data=$(DATA)) $(if $(NET),net)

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
	cp docs/assets/theme.css docs/assets/terminal.svg docs/assets/nif-python-poster.jpg \
	    docs/assets/unkernel-nif-python-setup.mp4 \
	    docs/assets/unkernel-nif-python.mp4 _build/pages/assets/
	rebar3 ex_doc -f html -n https://benoitc.github.io/unkernel_beam/docs \
	    -o "$(CURDIR)/_build/pages/docs"
	cp docs/ex_doc_config.js _build/pages/docs/docs_config.js

clean:
	rebar3 clean

distclean: clean
	rm -f priv/unkernel.wasm priv/unkernel.version priv/*.erofs \
	    priv/freebsd.wasm priv/freebsd.version priv/freebsd-minimal.uzip \
	    priv/uk_*_nif.beam priv/uk_*_nif.so priv/uk_*_nif.w2n.stamp \
	    priv/unkernel.prebuilt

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
