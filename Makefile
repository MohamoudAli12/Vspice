# Builds the single Vspice binary. Needs only the Odin compiler (raylib ships
# with Odin's vendor collection and is linked statically).
#   make              optimised build  -> ./vspice
#   make debug        debug build      -> ./vspice
#   make install      build and install to ~/.local/bin (Linux: plus menu entry and icons)
#   make uninstall    remove what install put there
#   make test         vet + unit tests + command-line tests
#   make vet          the compiler's checks for unused and shadowed names (all platforms)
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

SRC := $(wildcard src/*.odin) $(wildcard src/lua_plugin/lualex/*.odin) $(wildcard config/*.edn) symbols/standard.edn models/standard.lib assets/vspice.rc assets/vspice.ico $(wildcard assets/icons/*.png)

# The Lua blocks' plugin: an OSDI library that ngspice and VACASK load (src/lua_plugin, with
# Lua compiled in from src/lua_plugin/lua-5.4.9), which Vspice embeds and also asks to check a
# block. tools/build_plugin.sh builds it for this computer (CI runs it on each platform).
PLUGIN     := build/vspice_lua.osdi
PLUGIN_SRC := $(wildcard src/lua_plugin/*.odin) $(wildcard src/lua_plugin/*/*.odin) src/lua_plugin/start.c \
              $(wildcard src/lua_plugin/lua-5.4.9/src/*.[ch]) tools/build_plugin.sh
PLUGIN_DEP := $(PLUGIN)

.PHONY: all debug install uninstall clean test vet test-unit test-cli test-gui built plugin

all: vspice

vspice: $(SRC) $(PLUGIN_DEP) build/version
	odin build src -out:vspice -o:speed -define:VSPICE_VERSION=v$(VERSION) $(ODINFLAGS)
	@echo "built $$(./vspice --version)"

plugin: $(PLUGIN)

$(PLUGIN): $(PLUGIN_SRC)
	tools/build_plugin.sh

build/version: FORCE
	@mkdir -p build
	@if [ ! -e $@ ] || [ "$$(cat $@)" != '$(VERSION)' ]; then echo '$(VERSION)' > $@; fi

built:
	@if [ ! -e vspice ] || [ -n "$$(find $(SRC) $(PLUGIN_SRC) -newer vspice)" ]; then \
		$(MAKE) --no-print-directory vspice; \
	fi

debug: $(PLUGIN_DEP)
	odin build src -out:vspice -debug -define:VSPICE_VERSION=v$(VERSION) $(ODINFLAGS)

# Linux also gets a menu entry and icons, so launchers (rofi, GNOME, KDE) find
# Vspice. Only these exact files are written, and uninstall removes only them.
DATADIR  ?= $(PREFIX)/share
DESKTOP  := $(DATADIR)/applications/vspice.desktop
ICONS    := $(foreach s,16 24 32 48 64 128 256 512,$(DATADIR)/icons/hicolor/$(s)x$(s)/apps/vspice.png)
LINUX    := $(if $(filter Linux,$(shell uname -s 2>/dev/null)),yes,)

install: built
	install -Dm755 vspice $(BINDIR)/vspice
ifeq ($(LINUX),yes)
	@for f in $(ICONS); do s=$$(basename $$(dirname $$(dirname $$f))); install -Dm644 assets/icons/$${s%x*}.png $$f; done
	@mkdir -p build
	sed 's|^Exec=vspice|Exec=$(BINDIR)/vspice|' assets/vspice.desktop > build/vspice.desktop
	install -Dm644 build/vspice.desktop $(DESKTOP)
	@echo "installed the menu entry $(DESKTOP) and icons under $(DATADIR)/icons/hicolor"
endif
	@echo "installed $$($(BINDIR)/vspice --version) to $(BINDIR)/vspice"

uninstall:
	rm -f $(BINDIR)/vspice
ifeq ($(LINUX),yes)
	rm -f $(DESKTOP) $(ICONS)
endif

# The tests use a throw-away config folder (build/testcfg), never ~/.config/vspice.
vet:
	odin check src -vet
	odin check src/lua_plugin -vet -no-entry-point
	odin check src -vet -target:windows_amd64
	odin check src -vet -target:darwin_arm64
	odin check src/lua_plugin -vet -no-entry-point -target:windows_amd64
	odin check src/lua_plugin -vet -no-entry-point -target:darwin_arm64

test-unit: $(PLUGIN_DEP)
	@mkdir -p build
	VSPICE_CONFIG_DIR=$(CURDIR)/build/testcfg odin test tests -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_TRACK_MEMORY=false -out:build/vspice-tests

test-cli: built
	tests/cli_test.sh ./vspice

test-gui: built
	tests/gui_smoke.sh ./vspice

test: vet test-unit test-cli

clean:
	rm -f vspice
	rm -rf build

FORCE:
