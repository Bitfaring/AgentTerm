ifeq ($(UNAME),Darwin)
IOS_FOLDER   := client/swift/iOS
IOS_OUT      := $(CURDIR)/target/ios
IOS_APP      := $(IOS_OUT)/Build/Products/Debug-iphonesimulator/AgentTerm.app
# Of a debug build, whatever CHANNEL is: Xcode's configuration decides it.
IOS_BUNDLE   := com.manhpham.agentterm.dev
# The simulator run-ios uses, by its id. Without it, one that is on, or the first iPhone.
IOS_DEVICE   ?=
IOS_BUILD    := xcodebuild -project $(IOS_FOLDER)/AgentTerm.xcodeproj -scheme AgentTerm \
                -destination 'generic/platform=iOS Simulator' -derivedDataPath $(IOS_OUT) -quiet

xcodegen:
	cd $(IOS_FOLDER) && xcodegen --quiet

build-ios: native xcodegen
	$(IOS_BUILD) -configuration Debug build

release-ios: native xcodegen
	$(IOS_BUILD) -configuration Release build

run-ios: build-ios
	@device="$(IOS_DEVICE)"; \
	if [ -z "$$device" ]; then \
		device=$$(xcrun simctl list devices booted | grep -E '^ +iPhone' | grep -oE '[0-9A-F-]{36}' | head -1); \
	fi; \
	if [ -z "$$device" ]; then \
		device=$$(xcrun simctl list devices available | grep -E '^ +iPhone' | grep -oE '[0-9A-F-]{36}' | head -1); \
	fi; \
	if [ -z "$$device" ]; then echo "make run-ios: there is no iPhone simulator"; exit 1; fi; \
	open -a Simulator --args -CurrentDeviceUDID "$$device" && \
	xcrun simctl bootstatus "$$device" -b && \
	xcrun simctl install "$$device" "$(IOS_APP)" && \
	xcrun simctl launch "$$device" $(IOS_BUNDLE)

# In a simulator it makes for itself. Needs Tailscale to be on. ARGS is what `xcodebuild test` takes,
# DEVICE_TYPE another device, SHOTS a folder for pictures.
test-ios: native
	scripts/test-ios.sh $(ARGS)
else
xcodegen build-ios release-ios run-ios test-ios:
	$(error make $@: needs macOS and Xcode)
endif

.PHONY: xcodegen build-ios release-ios run-ios test-ios
