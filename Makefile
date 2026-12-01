# The kernel is GPL-2.0 and somebody else's build, so it is fetched, not
# committed. This is the npm package the unkernel CLI ships; only its
# `dist/unkernel.wasm' is kept.
UNKERNEL_VERSION = 0.3.0-261130-3ef745b

# The FreeBSD kernel and its minimal image, from the boot page of
# stass/freebsd-unkernel: a build of stass/freebsd-src-wasm at
# FREEBSD_KERNEL_COMMIT, linking unkernel at FREEBSD_UNKERNEL_COMMIT. The
# page keeps no versions, so both files are pinned by their SHA-256, and
# `make freebsd' refuses a page that holds another build. GPL too: fetched,
# not committed.
FREEBSD_KERNEL_COMMIT = 80cb91a1504d2664601c93d2ee40747ed805c944
FREEBSD_UNKERNEL_COMMIT = ad2302694d52105f94d9ea5afeaf92ad22deca12
FREEBSD_KERNEL_SHA256 = 37eceff305167068e890b974cfef84cf96df3107769808c877e529717d32e260
FREEBSD_IMAGE_SHA256 = 42b0f482040a9e716803eba60c57b83833836c84223815e9a12e238afc7925dc
FREEBSD_PINS = $(FREEBSD_KERNEL_COMMIT) $(FREEBSD_UNKERNEL_COMMIT) \
               $(FREEBSD_KERNEL_SHA256) $(FREEBSD_IMAGE_SHA256)

.PHONY: all fetch unit hot alpine debian freebsd run tcp shell test boot-test docs clean distclean FORCE

all: priv/unkernel.wasm
	rebar3 compile

fetch: priv/unkernel.wasm

# Fetched again when UNKERNEL_VERSION changes: the stamp is rewritten only
# then, and a kernel older than its stamp is replaced.
priv/unkernel.wasm: priv/unkernel.version
	mkdir -p priv/.fetch
	cd priv/.fetch && npm pack unkernel@$(UNKERNEL_VERSION) --silent >/dev/null
	tar -xzf priv/.fetch/unkernel-$(UNKERNEL_VERSION).tgz -C priv/.fetch package/dist/unkernel.wasm
	mv priv/.fetch/package/dist/unkernel.wasm $@
	rm -rf priv/.fetch

priv/unkernel.version: FORCE
	@echo '$(UNKERNEL_VERSION)' | cmp -s - $@ || echo '$(UNKERNEL_VERSION)' > $@

# The kernel's compiled code, built ahead of time from the functions a boot to
# the prompt spends its time in (`priv/unkernel.hot'), which `uk_vm' loads
# while it starts the kernel. A few minutes and 7 GB of memory; without it
# the kernel boots interpreted. A unit fits one erlang_wasm
# release, so the script runs again when `rebar.lock' changes and builds the
# unit again if it was made for another release: the new release would refuse
# the old one at boot and the kernel would boot interpreted, without an error.
unit: all priv/unkernel.wasm.unit

priv/unkernel.wasm.unit: priv/unkernel.wasm priv/unkernel.hot rebar.lock
	escript _build/default/lib/wasm/scripts/wasm-units.escript _build/default/lib/unkernel_beam

# Writes `priv/unkernel.hot' again from boots of this kernel, about seven
# minutes. A function index belongs to one kernel build, so run it when
# UNKERNEL_VERSION changes and commit the list with the new version.
hot: all
	escript scripts/hot-functions.escript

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
# KERNEL=freebsd boots FreeBSD instead of Linux, DISTRO=alpine or debian
# boots that distro instead of the base shell, DATA=PATH keeps its changes
# on a data disk there, NET=1 gives the guest a network, and RESTORE=FILE
# starts from a snapshot instead.
run: all $(if $(DISTRO),priv/$(DISTRO).erofs) $(if $(filter freebsd,$(KERNEL)),priv/freebsd-minimal.uzip)
	erl -noshell -pa _build/default/lib/*/ebin -s unkernel_beam main \
	    $(if $(KERNEL),kernel=$(KERNEL)) \
	    $(if $(DISTRO),distro=$(DISTRO)) $(if $(DATA),data=$(DATA)) $(if $(NET),net) \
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

clean:
	rebar3 clean

distclean: clean
	rm -f priv/unkernel.wasm priv/unkernel.version priv/*.erofs \
	    priv/freebsd.wasm priv/freebsd.version priv/freebsd-minimal.uzip
