# Requires GNU make. Runs on Windows, macOS and Linux.
#
# This file is only the way in: it keeps the shared targets (bootstrap, check, clean) and includes the
# pieces under make/. One file per platform: another platform is another make/<name>.mk and one
# include line below. `make` alone prints make/help.txt and builds nothing.
#
#   make/toolchain.mk   what differs by the computer it runs on (included first)
#   make/core.mk        the Cargo workspace: native, debug, release, test, market, the host
#   make/windows.mk     the Windows app
#   make/macos.mk       the Mac app
#   make/linux.mk       the Linux app
#   make/ios.mk         the iPhone app, in the simulator
#   make/android.mk     the Android app
#   make/apple.mk       the released Swift app: make apple-<target> is `make <target>` in client/apple
#   make/codestyle.mk   format and lint
#
# What a target runs is also written out in docs/BUILD.md, for who has no make.

.DEFAULT_GOAL := help

include make/toolchain.mk
include make/core.mk
include make/windows.mk
include make/macos.mk
include make/linux.mk
include make/ios.mk
include make/android.mk
include make/apple.mk
include make/codestyle.mk

help:
	@$(HELPCAT)

bootstrap:
	@$(BOOTSTRAP)

# What is run before a commit.
check: lint test

# Only what these targets build. All of target/ is not deleted: a host that sessions run in may have
# been built in a folder of its own there.
clean:
	cargo clean --profile dev
	cargo clean --release
	@$(RMDIST)

.PHONY: help bootstrap check clean
