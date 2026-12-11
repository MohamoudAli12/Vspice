# Builds the single Vspice binary. Needs only the Odin compiler (raylib ships
# with Odin's vendor collection and is linked statically). FreeBSD, OpenBSD and
# NetBSD: GNU make (gmake), curl, clang and the X11 headers, see BSD below.
#   make              optimised build  -> ./vspice
#   make debug        debug build      -> ./vspice
#   make install      build and install to ~/.local/bin (Linux: plus menu entry and icons)
#   make uninstall    remove what install put there
#   make test         vet + unit tests + command-line tests
#   make vet          the compiler's checks for unused and shadowed names (all platforms, the BSDs too)
#   make test-unit    unit tests (tests/*.odin, `odin test`)
#   make test-cli     end-to-end tests of the built binary (needs ngspice on the PATH)
#   make test-gui     GUI smoke test on a virtual display (Linux, needs xvfb-run)
#   make plugin       the Lua blocks' plugin (build/vspice_lua.osdi; Vspice embeds it)
#   make clean        remove the built binary

PREFIX   ?= $(HOME)/.local
BINDIR   ?= $(PREFIX)/bin

# Version baked into the binary: dev-<short git hash>, or "dev" outside a git
# checkout. Release builds pass the tag instead: make VERSION=2026-11
VERSION  ?= dev-$(shell git rev-parse --short HEAD 2>/dev/null || echo unknown)
VERSION  := $(patsubst dev-unknown,dev,$(VERSION))

ODINFLAGS ?=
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
RAYLIB_VERSION := 6.0
RAYLIB_SHA256  := 2b3ee1e2120c7a0796b33062c7e9a694dd8a8caa56a96319ac8c8ecf54a90d0b
ODIN_RAYLIB    := $(shell sed -n 's/^VERSION :: "\(.*\)"$$/\1/p' "$$(odin root)/vendor/raylib/raylib.odin")
ifneq ($(ODIN_RAYLIB),$(RAYLIB_VERSION))
$(error Odin's raylib binding is version $(ODIN_RAYLIB), the Makefile builds $(RAYLIB_VERSION): update RAYLIB_VERSION and RAYLIB_SHA256)
endif
X11_DIR  := $(if $(filter OpenBSD,$(UNAME)),/usr/X11R6/lib,$(if $(filter NetBSD,$(UNAME)),/usr/X11R7/lib,/usr/local/lib))
BSD_LIBS := $(BSD_DIR)/libraylib.a $(if $(wildcard /usr/lib/libdl.*),,$(BSD_DIR)/libdl.a)
LINKFLAGS := -extra-linker-flags:"-L$(CURDIR)/$(BSD_DIR) -L$(X11_DIR) -Wl,-rpath,$(X11_DIR) -lX11 -lpthread -lm"
endif

SRC := $(wildcard src/*.odin) $(wildcard src/lua_plugin/lualex/*.odin) $(wildcard config/*.edn) symbols/standard.edn models/standard.lib assets/vspice.rc assets/vspice.ico $(wildcard assets/icons/*.png)

# The Lua blocks' plugin: an OSDI library that ngspice and VACASK load (src/lua_plugin, with
# Lua compiled in from src/lua_plugin/lua-5.4.9), which Vspice embeds and also asks to check a
# block. tools/build_plugin.sh builds it for this computer (CI runs it on each platform).
PLUGIN     := build/vspice_lua.osdi
PLUGIN_SRC := $(wildcard src/lua_plugin/*.odin) $(wildcard src/lua_plugin/*/*.odin) src/lua_plugin/start.c \
              $(wildcard src/lua_plugin/lua-5.4.9/src/*.[ch]) tools/build_plugin.sh
# what every build of Vspice or its tests needs first
BUILD_DEP  := $(PLUGIN) $(BSD_LIBS)

.PHONY: all debug install uninstall clean test vet test-unit test-cli test-gui built plugin

all: vspice

vspice: $(SRC) $(BUILD_DEP) build/version
	odin build src -out:vspice -o:speed -define:VSPICE_VERSION=v$(VERSION) $(ODINFLAGS) $(LINKFLAGS)
	@echo "built $$(./vspice --version)"

plugin: $(PLUGIN)

$(PLUGIN): $(PLUGIN_SRC)
	tools/build_plugin.sh

$(BSD_DIR)/libraylib.a: tools/build_raylib.sh tools/lib.sh
	tools/build_raylib.sh $(RAYLIB_VERSION) $(RAYLIB_SHA256) $(BSD_DIR)

$(BSD_DIR)/libdl.a:
	@mkdir -p $(BSD_DIR)
	echo 'static int vspice_no_libdl;' | cc -x c -c -o $(BSD_DIR)/no_libdl.o -
	ar rcs $@ $(BSD_DIR)/no_libdl.o

build/version: FORCE
	@mkdir -p build
	@if [ ! -e $@ ] || [ "$$(cat $@)" != '$(VERSION)' ]; then echo '$(VERSION)' > $@; fi

built:
	@if [ ! -e vspice ] || [ -n "$$(find $(SRC) $(PLUGIN_SRC) -newer vspice)" ]; then \
		$(MAKE) --no-print-directory vspice; \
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

install: built
	$(call install_file,755,vspice,$(BINDIR)/vspice)
ifeq ($(FREEDESKTOP),yes)
	@for f in $(ICONS); do d=$$(dirname $$f); s=$$(basename $$(dirname $$d)); mkdir -p "$$d" && install -m 644 assets/icons/$${s%x*}.png "$$f"; done
	@mkdir -p build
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

# The tests use a throw-away config folder (build/testcfg), never ~/.config/vspice.
vet:
	@for t in "" $(VET_TARGETS); do \
		echo "odin check: $${t:-this system}"; \
		odin check src -vet $${t:+-target:$$t} && \
		odin check src/lua_plugin -vet -no-entry-point $${t:+-target:$$t} || exit 1; \
	done

test-unit: $(BUILD_DEP)
	@mkdir -p build
	VSPICE_CONFIG_DIR=$(CURDIR)/build/testcfg odin test tests -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_TRACK_MEMORY=false -out:build/vspice-tests $(LINKFLAGS)

test-cli: built
	tests/cli_test.sh ./vspice

test-gui: built
	tests/gui_smoke.sh ./vspice

test: vet test-unit test-cli

clean:
	rm -f vspice
	rm -rf build

FORCE:
