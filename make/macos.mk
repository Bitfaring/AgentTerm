ifeq ($(UNAME),Darwin)
MACOS_APP := dist/mac/$(if $(filter release,$(CHANNEL)),AgentTerm,AgentTerm Dev).app

build-macos: native
	CONFIG=debug scripts/bundle-mac.sh

release-macos: native
	CONFIG=release scripts/bundle-mac.sh

run-macos: build-macos
	open "$(MACOS_APP)" $(if $(ARGS),--args $(ARGS))

# ARGS is what `swift test` takes, SHOTS a folder for pictures of the window.
test-macos: native
	scripts/test-mac.sh $(ARGS)
else
build-macos release-macos run-macos test-macos:
	$(error make $@: needs macOS and Xcode)
endif

.PHONY: build-macos release-macos run-macos test-macos
