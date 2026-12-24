ifeq ($(UNAME),Windows)
WINDOWS_BUILD := cargo build --locked -p agenttermd -p agentterm-windows $(call features,agentterm-windows)

build-windows: native
	$(WINDOWS_BUILD)

release-windows: native
	$(WINDOWS_BUILD) --release

run-windows: build-windows
	start "" "$(TARGET_DIR)\debug\AgentTerm.exe" $(ARGS)
else
build-windows release-windows run-windows:
	$(error make $@: needs Windows and the Visual Studio C++ build tools)
endif

.PHONY: build-windows release-windows run-windows
