# SPDX-License-Identifier: GPL-2.0-only
# de10-nano-linux: build U-Boot, kernel, device tree, Debian rootfs and a
# flashable SD card image for the Terasic DE10-Nano.
#
#   make deps      install host packages (apt, needs sudo)
#   make image     build everything -> out/de10-nano.img (+ .img.xz)
#   make uboot | kernel | dtbs | rootfs
#   make modules   build the out-of-tree drivers in drivers/ -> out/modules/
#   make fpga      build hw/$(FPGA_DESIGN) -> out/fpga/<design>.rbf (Quartus)
#   make sw        build board tools in sw/ -> out/sw/ (static ARM binaries)
#   make sim       run the HDL testbenches in hw/ip/*/tb/ (Icarus Verilog)
#   make wave TB=<name>  open a testbench's waveform in GTKWave
#   make hdl-lint  Verilator lint of hw/ip/*/rtl/
#   make hdl-view BLOCK=<module>  synthesize one block and open it in Quartus
#   make deps-hdl  install the simulation tools (apt, needs sudo)
#   make release   image safe to publish -> out/release/ (see docs/building.md)
#   make check-lock  compare the built rootfs with bsp/rootfs/packages.lock
#   make lock      update packages.lock from the built rootfs
#   make lint      shellcheck all scripts
#   make clean     remove build output, keep fetched sources and caches
#   make distclean remove out/ and src/
#
# Settings (command line, environment, or an untracked local.mk):
#   USER_NAME      login user, member of sudo         (default: de10)
#   USER_PASSWORD  its password; if not set, "de10nano" is used and must be
#                  changed at first login
#   BOARD_HOSTNAME hostname                           (default: de10-nano)
#   SSH_KEY_ONLY   1: SSH accepts keys only, no passwords (needs
#                  bsp/rootfs/overlay/authorized_keys). The serial console
#                  still takes the password.               (default: off)
#   RBF            optional FPGA image copied to the boot partition as
#                  soc_system.rbf; U-Boot programs it at boot
#   JOBS           parallel jobs                      (default: nproc)

SHELL := /bin/bash
.SHELLFLAGS := -euo pipefail -c
.DEFAULT_GOAL := image
.DELETE_ON_ERROR:
# Lets a prerequisite use the stem twice ($$*), e.g. hw/$$*/$$*.dtso.
.SECONDEXPANSION:
# Stages run in order; each sub-build uses -j$(JOBS) internally.
.NOTPARALLEL:

include versions.conf
# A release uses the defaults only, never someone's local.mk.
ifeq ($(filter release,$(MAKECMDGOALS))$(DE10_RELEASE),)
-include local.mk
endif

TOP     := $(CURDIR)
SRC     := $(TOP)/src
OUT     := $(TOP)/out
BUILD   := $(OUT)/build
CACHE   := $(OUT)/cache
SCRIPTS := $(TOP)/bsp/scripts
JOBS    ?= $(shell nproc)

USER_NAME      ?= de10
BOARD_HOSTNAME ?= de10-nano
RBF            ?=
SSH_KEY_ONLY   ?=
# Public key(s) installed for USER_NAME, if the file exists. Git ignores it.
AUTHORIZED_KEYS ?= $(TOP)/bsp/rootfs/overlay/authorized_keys
ifeq ($(origin USER_PASSWORD),undefined)
USER_PASSWORD  := de10nano
PASSWORD_EXPIRE := 1
else
PASSWORD_EXPIRE := 0
endif
# Passed to recipes through the environment, never on a command line.
export USER_PASSWORD

# ---------------------------------------------------------------------------
# Host

DEPS_PKGS := \
	build-essential git ca-certificates bc bison flex cpio kmod rsync \
	libssl-dev libgnutls28-dev uuid-dev libncurses-dev \
	python3 python3-dev python3-setuptools python3-pyelftools swig \
	gcc-arm-linux-gnueabihf binutils-arm-linux-gnueabihf libc6-dev-armhf-cross \
	debootstrap debian-archive-keyring arch-test qemu-user qemu-user-binfmt \
	dosfstools mtools e2fsprogs fdisk xz-utils openssl shellcheck

.PHONY: deps check-host
deps:
	sudo apt-get update
	sudo apt-get install -y --no-install-recommends $(DEPS_PKGS)
	$(SCRIPTS)/check-host.sh

check-host:
	@$(SCRIPTS)/check-host.sh

# Version files change only when the pinned value changes, so bumping one
# component in versions.conf does not rebuild the others.
$(BUILD)/%.version: FORCE
	@mkdir -p $(@D)
	@echo '$(VERSION_$*)' | cmp -s - $@ || echo '$(VERSION_$*)' > $@
VERSION_u-boot := $(UBOOT_REPO) $(UBOOT_TAG) $(UBOOT_COMMIT) $(UBOOT_DEFCONFIG) $(CROSS_COMPILE) debug=$(UBOOT_DEBUG)
VERSION_linux  := $(LINUX_REPO) $(LINUX_TAG) $(LINUX_COMMIT) $(LINUX_DEFCONFIG) $(CROSS_COMPILE)
VERSION_debian := $(DEBIAN_SUITE) $(DEBIAN_ARCH) $(DEBIAN_MIRROR) $(DEBIAN_SNAPSHOT)
VERSION_fpga   = $(QUARTUS_ROOTDIR) compress=$(RBF_COMPRESS)

# ---------------------------------------------------------------------------
# U-Boot

UBOOT_SRC   := $(SRC)/u-boot
UBOOT_BUILD := $(BUILD)/u-boot
UBOOT_FRAGS := bsp/uboot/de10-nano.config
# UBOOT_DEBUG=1 also applies bsp/uboot/debug-patches/ (verbose SPL output).
# See docs/building.md.
UBOOT_DEBUG ?=
UBOOT_PATCHDIRS := bsp/uboot/patches $(if $(UBOOT_DEBUG),bsp/uboot/debug-patches)
# LOCALVERSION= keeps the version "2026.10" (no "-dirty" from our patches)
UBOOT_MAKE  := $(MAKE) -C $(UBOOT_SRC) O=$(UBOOT_BUILD) ARCH=arm CROSS_COMPILE=$(CROSS_COMPILE) LOCALVERSION=

$(UBOOT_SRC).fetched: $(BUILD)/u-boot.version $(wildcard $(addsuffix /*.patch,$(UBOOT_PATCHDIRS)))
	$(SCRIPTS)/fetch-src.sh $(UBOOT_SRC) $(UBOOT_REPO) $(UBOOT_TAG) $(UBOOT_COMMIT) $(UBOOT_PATCHDIRS)
	@touch $@

$(UBOOT_BUILD)/.config: $(UBOOT_SRC).fetched $(UBOOT_FRAGS)
	$(UBOOT_MAKE) $(UBOOT_DEFCONFIG)
	cd $(UBOOT_BUILD) && $(UBOOT_SRC)/scripts/kconfig/merge_config.sh -m .config $(addprefix $(TOP)/,$(UBOOT_FRAGS))
	$(UBOOT_MAKE) olddefconfig
	$(SCRIPTS)/check-config.sh $@ $(UBOOT_FRAGS)

.PHONY: uboot
uboot: check-host $(UBOOT_BUILD)/.config
	$(UBOOT_MAKE) -j$(JOBS)
	install -D -m 0644 $(UBOOT_BUILD)/u-boot-with-spl.sfp $(OUT)/u-boot-with-spl.sfp

# ---------------------------------------------------------------------------
# Kernel

LINUX_SRC   := $(SRC)/linux
LINUX_BUILD := $(BUILD)/linux
LINUX_FRAG  := bsp/kernel/de10-nano.config
MODULES_DIR := $(BUILD)/modules
# LOCALVERSION= (set but empty) stops the kernel appending "+" to the
# release string because the tree carries patches.
LINUX_MAKE  := $(MAKE) -C $(LINUX_SRC) O=$(LINUX_BUILD) ARCH=arm CROSS_COMPILE=$(CROSS_COMPILE) LOCALVERSION=

$(LINUX_SRC).fetched: $(BUILD)/linux.version $(wildcard bsp/kernel/patches/*.patch)
	$(SCRIPTS)/fetch-src.sh $(LINUX_SRC) $(LINUX_REPO) $(LINUX_TAG) $(LINUX_COMMIT) bsp/kernel/patches
	@touch $@

$(LINUX_BUILD)/.config: $(LINUX_SRC).fetched $(LINUX_FRAG)
	$(LINUX_MAKE) $(LINUX_DEFCONFIG)
	cd $(LINUX_BUILD) && $(LINUX_SRC)/scripts/kconfig/merge_config.sh -m .config $(TOP)/$(LINUX_FRAG)
	$(LINUX_MAKE) olddefconfig
	$(SCRIPTS)/check-config.sh $@ $(LINUX_FRAG)

.PHONY: kernel
kernel: check-host $(LINUX_BUILD)/.config
	$(LINUX_MAKE) -j$(JOBS) zImage modules
	rm -rf $(MODULES_DIR)
	$(LINUX_MAKE) INSTALL_MOD_PATH=$(MODULES_DIR) INSTALL_MOD_STRIP=1 modules_install
	install -D -m 0644 $(LINUX_BUILD)/arch/arm/boot/zImage $(OUT)/zImage
	$(LINUX_MAKE) -s --no-print-directory kernelrelease > $(OUT)/kernel.release

# ---------------------------------------------------------------------------
# Out-of-tree drivers: drivers/<name>/ with a Kbuild file, built against the
# pinned kernel. Objects go to out/build/drivers/<name>/ (MO=, so nothing is
# written into drivers/); the .ko files are installed into MODULES_DIR
# (lib/modules/<release>/updates/), which `make image` copies to the board,
# and copied to out/modules/ for scp during bring-up.

DRIVERS := $(patsubst %/Kbuild,%,$(sort $(wildcard drivers/*/Kbuild)))

.PHONY: modules
modules: kernel
	@mkdir -p $(OUT)/modules
	@for d in $(DRIVERS); do \
		n=$$(basename $$d); \
		echo ">> module $$n"; \
		$(LINUX_MAKE) M=$(TOP)/$$d MO=$(BUILD)/drivers/$$n W=1 modules; \
		$(LINUX_MAKE) M=$(TOP)/$$d MO=$(BUILD)/drivers/$$n \
			INSTALL_MOD_PATH=$(MODULES_DIR) INSTALL_MOD_STRIP=1 modules_install; \
		install -m 0644 $(BUILD)/drivers/$$n/*.ko $(OUT)/modules/; \
	done

# ---------------------------------------------------------------------------
# Device tree (built against the kernel tree's includes and dtc)

DTS_BOARD  := bsp/dts/socfpga_cyclone5_de10nano-bsp.dts
DTB        := $(OUT)/socfpga_cyclone5_de10nano.dtb
# Overlays: generic ones in bsp/dts/overlays/, and one per FPGA design next to
# the design (hw/<name>/<name>.dtso, built as <name>.dtbo).
OVERLAYS   := $(patsubst bsp/dts/overlays/%.dtso,$(OUT)/overlays/%.dtbo,$(wildcard bsp/dts/overlays/*.dtso)) \
	$(foreach d,$(wildcard hw/*/),$(if $(wildcard $(d)$(notdir $(d:/=)).dtso),$(OUT)/overlays/$(notdir $(d:/=)).dtbo))
DTC        := $(LINUX_BUILD)/scripts/dtc/dtc

$(DTC): $(LINUX_BUILD)/.config
	$(LINUX_MAKE) scripts_dtc

$(DTB): $(DTS_BOARD) $(DTC) $(LINUX_SRC).fetched $(SCRIPTS)/build-dtb.sh
	$(SCRIPTS)/build-dtb.sh $(LINUX_SRC) $(DTC) $< $@

$(OUT)/overlays/%.dtbo: bsp/dts/overlays/%.dtso $(DTC) $(LINUX_SRC).fetched $(SCRIPTS)/build-dtb.sh
	$(SCRIPTS)/build-dtb.sh $(LINUX_SRC) $(DTC) $< $@

$(OUT)/overlays/%.dtbo: hw/$$*/$$*.dtso $(DTC) $(LINUX_SRC).fetched $(SCRIPTS)/build-dtb.sh
	$(SCRIPTS)/build-dtb.sh $(LINUX_SRC) $(DTC) $< $@

.PHONY: dtbs
dtbs: check-host $(DTB) $(OVERLAYS)

# ---------------------------------------------------------------------------
# Root filesystem (generic; per-image settings are applied by build-image.sh)

ROOTFS_DIR    := $(BUILD)/rootfs
OVERLAY_FILES := $(shell find bsp/rootfs/overlay \( -type f -o -type l \) ! -path 'bsp/rootfs/overlay/authorized_keys' | sort)
ROOTFS_INPUTS := bsp/rootfs/packages.txt bsp/rootfs/setup.sh \
	$(SCRIPTS)/build-rootfs.sh $(BUILD)/debian.version $(BUILD)/overlay.list \
	$(OVERLAY_FILES)

# Changes when a file is added to or removed from the overlay (a removed file
# can't trigger a rebuild through its own timestamp).
$(BUILD)/overlay.list: FORCE
	@mkdir -p $(@D)
	@echo '$(OVERLAY_FILES)' | cmp -s - $@ || echo '$(OVERLAY_FILES)' > $@

$(BUILD)/rootfs.stamp: $(ROOTFS_INPUTS)
	@mkdir -p $(CACHE)
	sudo env ROOTFS_DIR=$(ROOTFS_DIR) CACHE_DIR=$(CACHE) \
		$(SCRIPTS)/build-rootfs.sh
	@touch $@

.PHONY: rootfs
rootfs: check-host $(BUILD)/rootfs.stamp
	@$(MAKE) -s check-lock || echo "rootfs: WARNING: packages differ from $(PACKAGES_LOCK) (see above)" >&2

# The exact package versions in the image, committed so that a change shows
# up in review and CI notices if a rebuild installs anything different.
PACKAGES_LOCK ?= bsp/rootfs/packages.lock

.PHONY: check-lock lock
check-lock:
	@[[ -f $(ROOTFS_DIR).packages ]] || { echo "check-lock: build the rootfs first" >&2; exit 1; }
	@diff -u --label $(PACKAGES_LOCK) --label 'built rootfs' \
		<(grep -v '^#' $(PACKAGES_LOCK) | LC_ALL=C sort) <(LC_ALL=C sort $(ROOTFS_DIR).packages) || \
		{ echo "check-lock: package versions differ. If that's intended (packages.txt or DEBIAN_SNAPSHOT changed), run 'make lock' and commit it." >&2; exit 1; }
	@echo "check-lock: $$(wc -l < $(ROOTFS_DIR).packages) packages match $(PACKAGES_LOCK)"

lock:
	@[[ -f $(ROOTFS_DIR).packages ]] || { echo "lock: build the rootfs first" >&2; exit 1; }
	{ sed -n '1,2p' $(PACKAGES_LOCK); LC_ALL=C sort $(ROOTFS_DIR).packages; } > $(PACKAGES_LOCK).new
	mv $(PACKAGES_LOCK).new $(PACKAGES_LOCK)

# ---------------------------------------------------------------------------
# FPGA (needs Quartus; not part of `make image`)

QUARTUS_ROOTDIR ?= $(HOME)/altera_lite/$(QUARTUS_VERSION)/quartus
FPGA_DESIGN     ?= base
# Must match the board's MSEL switches (SW10): `lwpio msel` on the board
# says which. 0 = plain, for SW10 all ON (MSEL 00000). See docs/fpga.md.
RBF_COMPRESS    ?= 0
FPGA_RBF        := $(OUT)/fpga/$(FPGA_DESIGN).rbf

.PHONY: fpga
fpga: $(FPGA_RBF)

$(FPGA_RBF): $(wildcard hw/$(FPGA_DESIGN)/* hw/ip/*/rtl/*.v hw/ip/*/rtl/*.tcl) $(SCRIPTS)/build-fpga.sh $(BUILD)/fpga.version
	QUARTUS_ROOTDIR=$(QUARTUS_ROOTDIR) RBF_COMPRESS=$(RBF_COMPRESS) \
		$(SCRIPTS)/build-fpga.sh hw/$(FPGA_DESIGN) $(BUILD)/fpga/$(FPGA_DESIGN) $@

# ---------------------------------------------------------------------------
# Board tools (sw/). Static, so they don't depend on the board's glibc.

SW_TOOLS := $(OUT)/sw/lwpio $(OUT)/sw/seqcheck $(OUT)/sw/scope-stream

.PHONY: sw
sw: $(SW_TOOLS) $(OUT)/sw/fftref $(OUT)/sw/fftref-neon

# One directory per tool: sw/<name>/<name>.c -> out/sw/<name>
$(SW_TOOLS): $(OUT)/sw/%: sw/$$*/$$*.c
	@mkdir -p $(@D)
	$(CROSS_COMPILE)gcc -O2 -Wall -Wextra -Werror -static -o $@ $<
	$(CROSS_COMPILE)strip $@

# scope-stream has its web page built in (.incbin of the file below).
$(OUT)/sw/scope-stream: sw/scope-stream/index.html

# fftref (milestone E1) needs libm, and is built twice for the benchmark:
# plain -O2, and with the NEON unit allowed to vectorise the float loops
# (-ffast-math: NEON's float isn't fully IEEE, so GCC only uses it with this).
$(OUT)/sw/fftref: sw/fftref/fftref.c
	@mkdir -p $(@D)
	$(CROSS_COMPILE)gcc -O2 -Wall -Wextra -Werror -static -o $@ $< -lm
	$(CROSS_COMPILE)strip $@

$(OUT)/sw/fftref-neon: sw/fftref/fftref.c
	@mkdir -p $(@D)
	$(CROSS_COMPILE)gcc -O3 -mfpu=neon -ffast-math -Wall -Wextra -Werror -static -o $@ $< -lm
	$(CROSS_COMPILE)strip $@

# ---------------------------------------------------------------------------
# SD card image

IMAGE := $(OUT)/de10-nano.img
# The FPGA designs' bitstreams, committed as hw/<design>/prebuilt/<design>.rbf
# (CI has no Quartus), installed in /usr/lib/firmware where the overlays'
# firmware-name finds them. `make prebuilt` refreshes them from out/fpga/.
FPGA_PREBUILT := $(sort $(wildcard hw/*/prebuilt/*.rbf))

.PHONY: image
image: uboot kernel modules dtbs rootfs $(SW_TOOLS)
	@umask 077 && printf '%s\n' "$$USER_PASSWORD" | openssl passwd -6 -stdin > $(BUILD)/password.hash
	sudo env ROOTFS_DIR=$(ROOTFS_DIR) STAGE_DIR=$(BUILD)/stage OUT_DIR=$(OUT) \
		IMAGE=$(IMAGE) MODULES_DIR=$(MODULES_DIR) \
		ZIMAGE=$(OUT)/zImage DTB=$(DTB) OVERLAYS_DIR=$(OUT)/overlays \
		UBOOT_SFP=$(OUT)/u-boot-with-spl.sfp RBF='$(abspath $(RBF))' \
		FPGA_PREBUILT='$(abspath $(FPGA_PREBUILT))' SW_BIN='$(abspath $(SW_TOOLS))' \
		USER_NAME='$(USER_NAME)' PASSWORD_HASH_FILE=$(BUILD)/password.hash \
		PASSWORD_EXPIRE=$(PASSWORD_EXPIRE) BOARD_HOSTNAME='$(BOARD_HOSTNAME)' \
		AUTHORIZED_KEYS='$(AUTHORIZED_KEYS)' \
		SSH_KEY_ONLY='$(SSH_KEY_ONLY)' \
		$(SCRIPTS)/build-image.sh
	@rm -f $(BUILD)/password.hash

# Copy a design's freshly built bitstream to hw/<design>/prebuilt/ with its
# checksum and the commit it was built from, to commit. Run after `make fpga
# FPGA_DESIGN=<design>` on a tree with no uncommitted changes under hw/.
.PHONY: prebuilt
prebuilt: $(FPGA_RBF)
	@[[ -z "$$(git status --porcelain -uall hw/ ':!hw/*/prebuilt/*')" ]] || { git status --short -uall hw/ ':!hw/*/prebuilt/*'; echo "prebuilt: commit the hw/ changes first, so the bitstream matches a commit" >&2; exit 1; }
	@mkdir -p hw/$(FPGA_DESIGN)/prebuilt
	cp $(FPGA_RBF) hw/$(FPGA_DESIGN)/prebuilt/
	cd hw/$(FPGA_DESIGN)/prebuilt && sha256sum $(FPGA_DESIGN).rbf > $(FPGA_DESIGN).rbf.sha256
	@echo "$(FPGA_DESIGN).rbf built from $$(git rev-parse --short HEAD) ($$(git log -1 --format=%cs)), Quartus $(QUARTUS_VERSION)" > hw/$(FPGA_DESIGN)/prebuilt/BUILT_FROM
	@cat hw/$(FPGA_DESIGN)/prebuilt/BUILT_FROM

# ---------------------------------------------------------------------------
# Release: an image anyone can download. Built from a clean checkout of a
# commit, with default settings and no SSH key; make-release.sh then checks
# the image itself before writing checksums.

RELEASE_DIR := $(OUT)/release
# Settings that would make the image someone's personal one.
RELEASE_FIXED := USER_NAME USER_PASSWORD BOARD_HOSTNAME SSH_KEY_ONLY RBF \
	AUTHORIZED_KEYS UBOOT_DEBUG
RELEASE_SET := $(strip $(foreach v,$(RELEASE_FIXED),$(if $(filter-out file undefined default,$(origin $(v))),$(v))))

.PHONY: release
release:
	@[[ -z '$(RELEASE_SET)' ]] || { echo "release: unset these (defaults only): $(RELEASE_SET)" >&2; exit 1; }
	@[[ -z "$$(git status --porcelain)" ]] || { git status --short; echo "release: commit or stash the changes above first" >&2; exit 1; }
	@# USER_PASSWORD is exported (it holds the default here); unset it so the
	@# inner make also sees it unset and expires the default password.
	env -u USER_PASSWORD $(MAKE) image DE10_RELEASE=1 AUTHORIZED_KEYS=
	$(MAKE) -s check-lock
	CROSS_COMPILE=$(CROSS_COMPILE) $(SCRIPTS)/make-release.sh $(IMAGE) $(ROOTFS_DIR).packages \
		$(RELEASE_DIR) de10-nano-$$(git describe --tags --always)

# ---------------------------------------------------------------------------
# HDL simulation and lint (Icarus Verilog, GTKWave, Verilator; no Quartus).
# Shared IP lives in hw/ip/<ip>/: rtl/ for synthesizable Verilog, tb/ for
# testbenches (tb_*.v) and simulation-only models; hw/ip/common/ holds the
# small building blocks the others reuse. See docs/fpga.md.

SIM_BUILD := $(BUILD)/sim
SIM_TBS   := $(sort $(wildcard hw/ip/*/tb/tb_*.v))
HDL_RTL   := $(sort $(wildcard hw/ip/*/rtl/*.v))
HDL_PKGS  := iverilog gtkwave verilator

.PHONY: deps-hdl sim wave hdl-lint hdl-view
deps-hdl:
	sudo apt-get install -y --no-install-recommends $(HDL_PKGS)

# The FFT and FIR testbenches (hw/ip/fft) read their expected values from
# files fftref writes into $(SIM_BUILD), built for the host first.
FFTREF_HOST := $(BUILD)/host/fftref

$(FFTREF_HOST): sw/fftref/fftref.c
	@mkdir -p $(@D)
	gcc -O2 -Wall -Wextra -Werror -o $@ $< -lm

sim: $(FFTREF_HOST)
	@mkdir -p $(SIM_BUILD)
	$(FFTREF_HOST) golden $(SIM_BUILD)
	$(SCRIPTS)/run-sim.sh $(SIM_BUILD) $(SIM_TBS)

wave:
	@[[ -n "$(TB)" ]] || { echo "usage: make wave TB=<testbench, e.g. tb_tick_gen>" >&2; exit 1; }
	@[[ -f $(SIM_BUILD)/$(TB).vcd ]] || { echo "no $(SIM_BUILD)/$(TB).vcd: run make sim first" >&2; exit 1; }
	@gtkw='$(firstword $(wildcard hw/ip/*/tb/$(TB).gtkw))'; \
	echo "gtkwave $(SIM_BUILD)/$(TB).vcd $$gtkw"; \
	gtkwave $(SIM_BUILD)/$(TB).vcd $$gtkw >/dev/null 2>&1 &

# Each file is linted as a top module; -y finds the modules it instantiates
# in the same rtl/ directory or in hw/ip/common/rtl.
hdl-lint:
	@command -v verilator >/dev/null || { echo "missing 'verilator' (run: make deps-hdl)" >&2; exit 1; }
	@if [[ -z "$(HDL_RTL)" ]]; then echo "hdl-lint: no files in hw/ip/*/rtl/ yet"; fi
	@for f in $(HDL_RTL); do \
		echo "verilator --lint-only -Wall $$f"; \
		verilator --lint-only -Wall -y "$$(dirname "$$f")" -y hw/ip/common/rtl "$$f"; \
	done

# Throwaway Quartus project per block, in out/build/hdl-view/<module>/.
hdl-view:
	@[[ -n "$(BLOCK)" ]] || { echo "usage: make hdl-view BLOCK=<module, e.g. sipo_reg>" >&2; exit 1; }
	$(SCRIPTS)/hdl-view.sh $(BUILD)/hdl-view $(BLOCK) --gui

# ---------------------------------------------------------------------------
# Housekeeping

.PHONY: lint clean distclean FORCE
lint:
	shellcheck -x $(SCRIPTS)/*.sh bsp/rootfs/setup.sh \
		$$(find bsp/rootfs/overlay -type f -path '*/sbin/*')

# The rootfs and stage trees are root-owned; refuse to delete them if anything
# is still mounted inside (an interrupted chroot build).
clean:
	@if findmnt -rno TARGET | grep -q '^$(BUILD)/'; then \
		echo "clean: mounts still active under $(BUILD); unmount them first" >&2; exit 1; fi
	@if [[ -e $(ROOTFS_DIR) || -e $(BUILD)/stage ]]; then sudo rm -rf $(ROOTFS_DIR) $(BUILD)/stage; fi
	rm -rf $(BUILD) $(OUT)/overlays $(OUT)/modules
	rm -f $(OUT)/zImage $(OUT)/kernel.release $(OUT)/*.dtb $(OUT)/u-boot-with-spl.sfp \
		$(IMAGE) $(IMAGE).xz

distclean: clean
	@if [[ -e $(CACHE) ]]; then sudo rm -rf $(CACHE); fi
	rm -rf $(OUT) $(SRC)

FORCE:
