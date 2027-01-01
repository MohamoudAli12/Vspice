# Vspice
# Copyright (C) 2026 Mohamoud Ali
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU Affero General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU Affero General Public License for more details.
#
# You should have received a copy of the GNU Affero General Public License
# along with this program.  If not, see <http://www.gnu.org/licenses/>.

# Builds the single Vspice binary. Needs only the Odin compiler (raylib ships
# with Odin's vendor collection and is linked statically). FreeBSD, OpenBSD and
# NetBSD: GNU make (gmake), curl, clang and the X11 headers, see BSD below.
#   make              optimised build  -> ./vspice
#   make debug        debug build      -> ./vspice
#   make install      build and install to ~/.local/bin (Linux: plus menu entry and icons), each step shown
#   make VERBOSE=1    build with each step shown: the compiler's stages and times, the linker's command
#   make uninstall    remove what install put there
#   make test         vet + unit tests + command-line tests
#   make vet          the compiler's checks for unused and shadowed names, casts and style (all platforms,
#                     the BSDs too), and that lines are at most 120 columns (tools/check_width.sh)
#   make test-unit    unit tests (tests/*.odin, `odin test`)
#   make test-cli     end-to-end tests of the built binary (needs ngspice on the PATH)
#   make test-converters  TI's converter models on Xyce and VACASK, where installed
#   make test-gui     GUI smoke test on a virtual display (Linux, needs xvfb-run)
#   make plugin       the Lua blocks' plugin (build/vspice_lua.osdi; Vspice embeds it)
#   make clean        remove the built binary

PREFIX   ?= $(HOME)/.local
BINDIR   ?= $(PREFIX)/bin

# Version baked into the binary: dev-<short git hash>, or "dev" outside a git
# checkout. Release builds pass the tag instead: make VERSION=2027-01.v01
VERSION  ?= dev-$(shell git rev-parse --short HEAD 2>/dev/null || echo unknown)
VERSION  := $(patsubst dev-unknown,dev,$(VERSION))

ODINFLAGS ?=
ifneq ($(VERBOSE),)
ODINFLAGS += -show-timings -show-system-calls
endif
# Windows: a GUI program, so no console window opens with it (src/win_console_windows.odin)
ifeq ($(OS),Windows_NT)
ODINFLAGS += -subsystem:windows
# the program icon (assets/vspice.rc -> assets/vspice.ico), compiled with rc.exe
ODINFLAGS += -resource:assets/vspice.rc
endif

# FreeBSD, OpenBSD, NetBSD: Odin ships no raylib for them (its binding asks the system
# for one), and the systems' packages are another version and keep GLFW to themselves,
# which Vspice calls too (src/idle.odin, src/popout.odin). So raylib is built here from
# source, at the version of Odin's binding, as the static library Odin ships elsewhere
# (tools/build_raylib.sh; needs curl, clang and the X11 headers), and linked with X11 as
# Odin links its own. NetBSD (and any system without a libdl) gets an empty libdl.a for
# Odin's core:sys/posix, which asks for one although dlopen is in libc there.
UNAME    := $(shell uname -s 2>/dev/null)
BSD_DIR  := build/bsd
ifneq ($(filter FreeBSD OpenBSD NetBSD,$(UNAME)),)
# the checksums of the raylib versions Odin's binding has had (6.0: dev-2026-09, 6.2: dev-2026-12)
RAYLIB_SHA256_6.0 := 2b3ee1e2120c7a0796b33062c7e9a694dd8a8caa56a96319ac8c8ecf54a90d0b
RAYLIB_SHA256_6.2 := df7a13129b1bec9e73a6962efff170beba310ee6eab8f94cd000b7316b4db5ee
RAYLIB_VERSION := $(shell sed -n 's/^VERSION :: "\(.*\)"$$/\1/p' "$$(odin root)/vendor/raylib/raylib.odin")
RAYLIB_SHA256  := $(RAYLIB_SHA256_$(RAYLIB_VERSION))
ifeq ($(RAYLIB_SHA256),)
$(error Odin's raylib binding is version $(RAYLIB_VERSION), which the Makefile has no checksum for: \
  add RAYLIB_SHA256_$(RAYLIB_VERSION))
endif
RAYLIB_DIR := $(BSD_DIR)/raylib-$(RAYLIB_VERSION)
X11_DIR  := /usr/local/lib
ifeq ($(UNAME),OpenBSD)
X11_DIR  := /usr/X11R6/lib
else ifeq ($(UNAME),NetBSD)
X11_DIR  := /usr/X11R7/lib
endif
BSD_LIBS := $(RAYLIB_DIR)/libraylib.a $(if $(wildcard /usr/lib/libdl.*),,$(BSD_DIR)/libdl.a)
LINKFLAGS := -extra-linker-flags:"-L$(CURDIR)/$(RAYLIB_DIR) -L$(CURDIR)/$(BSD_DIR) -L$(X11_DIR) \
              -Wl,-rpath,$(X11_DIR) -lX11 -lpthread -lm"
endif

SRC := $(wildcard src/*.odin) $(wildcard src/lua_plugin/lualex/*.odin) $(wildcard config/*.edn) \
       symbols/standard.edn models/standard.lib $(wildcard models/parts/*.lib) $(wildcard models/veriloga/*.va) \
       $(wildcard models/lua/*.lua) assets/vspice.rc assets/vspice.ico $(wildcard assets/icons/*.png)

# The Lua blocks' plugin: an OSDI library that ngspice and VACASK load (src/lua_plugin, with
# Lua compiled in from src/lua_plugin/lua-5.4.9), which Vspice embeds and also asks to check a
# block. tools/build_plugin.sh builds it for this computer (CI runs it on each platform).
PLUGIN     := build/vspice_lua.osdi
PLUGIN_SRC := $(wildcard src/lua_plugin/*.odin) $(wildcard src/lua_plugin/*/*.odin) src/lua_plugin/start.c \
              $(wildcard src/lua_plugin/lua-5.4.9/src/*.[ch]) tools/build_plugin.sh
# what every build of Vspice or its tests needs first
BUILD_DEP  := $(PLUGIN) $(BSD_LIBS)

.PHONY: all debug install uninstall clean test vet test-unit test-cli test-gui test-converters built plugin

all: vspice

vspice: $(SRC) $(BUILD_DEP) build/version
	odin build src -out:vspice -o:speed -define:VSPICE_VERSION=v$(VERSION) $(ODINFLAGS) $(LINKFLAGS)
	@echo "built $$(./vspice --version)"

plugin: $(PLUGIN)

$(PLUGIN): $(PLUGIN_SRC)
	tools/build_plugin.sh

$(RAYLIB_DIR)/libraylib.a: tools/build_raylib.sh tools/lib.sh
	tools/build_raylib.sh $(RAYLIB_VERSION) $(RAYLIB_SHA256) $(RAYLIB_DIR)

$(BSD_DIR)/libdl.a: tools/libdl_stub.sh
	tools/libdl_stub.sh $(BSD_DIR)

build/version: FORCE
	@mkdir -p build
	@if [ ! -e $@ ] || [ "$$(cat $@)" != '$(VERSION)' ]; then echo '$(VERSION)' > $@; fi

built:
	@if [ ! -e vspice ] || [ -n "$$(find $(SRC) $(PLUGIN_SRC) -newer vspice)" ]; then \
		$(MAKE) --no-print-directory vspice; \
	else \
		echo "vspice is up to date, nothing to compile"; \
	fi

debug: $(BUILD_DEP)
	odin build src -out:vspice -debug -define:VSPICE_VERSION=v$(VERSION) $(ODINFLAGS) $(LINKFLAGS)

# Linux also gets a menu entry and icons, so launchers (rofi, GNOME, KDE) find
# Vspice. Only these exact files are written, and uninstall removes only them.
DATADIR  ?= $(PREFIX)/share
DESKTOP  := $(DATADIR)/applications/vspice.desktop
ICONS    := $(foreach s,16 24 32 48 64 128 256 512,$(DATADIR)/icons/hicolor/$(s)x$(s)/apps/vspice.png)
# (the BSDs follow the same freedesktop rules)
FREEDESKTOP := $(if $(filter Linux FreeBSD OpenBSD NetBSD,$(UNAME)),yes,)

# $(call install_file,MODE,FROM,TO): the folder made first (the BSDs' install has no -D)
install_file = mkdir -p "$(dir $(3))" && install -m $(1) "$(2)" "$(3)"

# exported: `built` compiles in a make of its own, and tools/build_plugin.sh reads it
install: export VERBOSE := 1
install: built
	$(call install_file,755,vspice,$(BINDIR)/vspice)
ifeq ($(FREEDESKTOP),yes)
	@for f in $(ICONS); do \
		d=$$(dirname $$f); s=$$(basename $$(dirname $$d)); \
		(set -x; mkdir -p "$$d" && install -m 644 assets/icons/$${s%x*}.png "$$f") || exit 1; \
	done
	mkdir -p build
	sed 's|^Exec=vspice|Exec=$(BINDIR)/vspice|' assets/vspice.desktop > build/vspice.desktop
	$(call install_file,644,build/vspice.desktop,$(DESKTOP))
	@echo "installed the menu entry $(DESKTOP) and icons under $(DATADIR)/icons/hicolor"
endif
	@echo "installed $$($(BINDIR)/vspice --version) to $(BINDIR)/vspice"

uninstall:
	rm -f $(BINDIR)/vspice
ifeq ($(FREEDESKTOP),yes)
	rm -f $(DESKTOP) $(ICONS)
endif

# The other systems vet checks for, besides this one
VET_TARGETS := windows_amd64 darwin_arm64 freebsd_amd64 freebsd_arm64 openbsd_amd64 netbsd_amd64 netbsd_arm64

VET_FLAGS   := -vet -vet-style -vet-semicolon -vet-cast -vet-tabs

vet:
	tools/check_width.sh
	@for t in "" $(VET_TARGETS); do \
		echo "odin check: $${t:-this system}"; \
		odin check src $(VET_FLAGS) $${t:+-target:$$t} && \
		odin check src/lua_plugin $(VET_FLAGS) -no-entry-point $${t:+-target:$$t} && \
		odin check tests $(VET_FLAGS) -no-entry-point $${t:+-target:$$t} || exit 1; \
	done

# The tests use a throw-away config folder (build/testcfg), never ~/.config/vspice.
test-unit: $(BUILD_DEP)
	@mkdir -p build
	VSPICE_CONFIG_DIR=$(CURDIR)/build/testcfg odin test tests -define:ODIN_TEST_THREADS=1 \
		-define:ODIN_TEST_TRACK_MEMORY=false -out:build/vspice-tests $(LINKFLAGS)

test-cli: built
	tests/cli_test.sh ./vspice

# TI's converter models on Xyce and VACASK (those in the models folder)
test-converters: built
	tests/converter_test.sh ./vspice

test-gui: built
	tests/gui_smoke.sh ./vspice

test: vet test-unit test-cli

clean:
	rm -f vspice
	rm -rf build

FORCE:
