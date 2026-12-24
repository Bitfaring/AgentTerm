ifeq ($(UNAME),Linux)
LINUX_BUILD := cargo build --locked -p agenttermd -p agentterm-linux $(call features,agentterm-linux)

build-linux: native
	$(LINUX_BUILD)

release-linux: native
	$(LINUX_BUILD) --release

run-linux: build-linux
	target/debug/agentterm-linux $(ARGS)

# SHOTS names a folder for pictures of the window.
test-linux: native
	scripts/test-linux.sh

# The package for Debian and Ubuntu, in dist/linux.
dist-linux: native
	CONFIG=release scripts/bundle-linux.sh
else
build-linux release-linux run-linux test-linux dist-linux:
	$(error make $@: needs Linux with GTK 4.14 or later)
endif

.PHONY: build-linux release-linux run-linux test-linux dist-linux
