CC      ?= cc
GLIB_COMPILE_RESOURCES ?= glib-compile-resources
CFLAGS  ?= -O2 -g -Wall -Wextra
# Deferred (=) so that building only the headless CLI never asks pkg-config
# for GTK: `make testlag-cli` works on a machine with GLib but no GTK.
GTK_CFLAGS  = $(shell pkg-config --cflags gtk+-3.0)
GTK_LIBS    = $(shell pkg-config --libs gtk+-3.0)
GLIB_CFLAGS = $(shell pkg-config --cflags glib-2.0)
GLIB_LIBS   = $(shell pkg-config --libs glib-2.0)

# Hardening: this program is routinely run as root.
HARDEN_CFLAGS  := -fstack-protector-strong -U_FORTIFY_SOURCE -D_FORTIFY_SOURCE=2 \
                  -fPIE -Wformat -Wformat-security
HARDEN_LDFLAGS := -pie -Wl,-z,relro,-z,now,-z,noexecstack

CFLAGS  += -Isrc -std=gnu11 $(HARDEN_CFLAGS)
LDFLAGS += $(HARDEN_LDFLAGS)

HDRS := src/lag.h src/tc.h src/profile.h src/ui.h src/cli.h src/askpass.h

# Backend + CLI: GLib only, shared by both binaries.
CORE_OBJ := src/tc.o src/profile.o src/cli.o
# GUI front end: GTK.
GUI_OBJ  := src/askpass.o src/main.o src/ui.o src/resources.o
OBJ      := $(CORE_OBJ) $(GUI_OBJ)

$(CORE_OBJ) src/main-cli.o: CFLAGS += $(GLIB_CFLAGS)
$(GUI_OBJ): CFLAGS += $(GTK_CFLAGS)

all: testlag

# GUI + CLI in one binary.
testlag: $(OBJ)
	$(CC) $(CFLAGS) $(LDFLAGS) -o $@ $(OBJ) $(GTK_LIBS) -lm

# Headless CLI only: needs GLib and iproute2 at runtime, no GTK.
cli: testlag-cli
testlag-cli: $(CORE_OBJ) src/main-cli.o
	$(CC) $(CFLAGS) $(LDFLAGS) -o $@ $(CORE_OBJ) src/main-cli.o $(GLIB_LIBS) -lm

src/%.o: src/%.c $(HDRS)
	$(CC) $(CFLAGS) -c $< -o $@

src/main-cli.o: src/main.c $(HDRS)
	$(CC) $(CFLAGS) -DTESTLAG_CLI_ONLY -c $< -o $@

src/resources.c: resources.xml logo-banner.png
	$(GLIB_COMPILE_RESOURCES) --sourcedir=. --generate-source --target=$@ resources.xml

# Headless backend test (no GTK needed).
test: test/test_tc test/test_sudo

test/test_tc: test/test_tc.c src/tc.c src/profile.c src/lag.h src/tc.h src/profile.h
	$(CC) $(CFLAGS) $(GLIB_CFLAGS) $(LDFLAGS) -Isrc -o $@ test/test_tc.c src/tc.c src/profile.c $(GLIB_LIBS) -lm

test/test_sudo: test/test_sudo.c src/tc.c src/tc.h src/lag.h
	$(CC) $(CFLAGS) $(GLIB_CFLAGS) $(LDFLAGS) -o $@ test/test_sudo.c src/tc.c $(GLIB_LIBS) -lm \
	    -Wl,--wrap=geteuid,--wrap=g_spawn_sync,--wrap=g_spawn_async_with_pipes

test/test_askpass: test/test_askpass.c src/askpass.c src/askpass.h
	$(CC) $(CFLAGS) $(GTK_CFLAGS) $(LDFLAGS) -o $@ test/test_askpass.c src/askpass.c $(GTK_LIBS) -lm

test/test_ui: src/resources.c test/test_ui.c src/ui.c src/ui.h src/tc.c src/tc.h src/profile.c src/profile.h src/lag.h
	$(CC) $(CFLAGS) $(GTK_CFLAGS) $(LDFLAGS) -o $@ test/test_ui.c src/tc.c src/profile.c src/resources.c $(GTK_LIBS) -lm \
	    -Wl,--wrap=tc_apply_interface,--wrap=tc_get_state_text

# Requires a graphical test display (Xvfb or Broadway).
test-gui: test/test_askpass test/test_ui
	./test/test_askpass
	./test/test_ui

# Run the backend test inside a private network namespace (needs user ns).
test-run: test
	./test/test_sudo
	unshare -r -n ./test/test_tc

test-standalone: testlag
	unshare -r -n python3 test/test_run.py

test-ingress: testlag
	unshare -r -n python3 test/test_ingress.py

# Same standalone lifecycle checks against the headless binary.
test-cli: testlag-cli
	unshare -r -n env TESTLAG_BIN=$(CURDIR)/testlag-cli python3 test/test_run.py
	unshare -r -n env TESTLAG_BIN=$(CURDIR)/testlag-cli python3 test/test_ingress.py

# Container image (distroless) and its end-to-end check. Needs Docker.
DOCKER ?= docker
IMAGE  ?= testlag:latest
docker-image:
	$(DOCKER) build -t $(IMAGE) .

docker-test: docker-image
	DOCKER=$(DOCKER) IMAGE=$(IMAGE) ./test/test_docker.sh

clean:
	rm -f testlag testlag-cli $(OBJ) src/main-cli.o src/resources.c \
	    test/test_tc test/test_sudo test/test_askpass test/test_ui

.PHONY: all cli test test-run test-gui test-ingress test-standalone test-cli \
        docker-image docker-test clean
