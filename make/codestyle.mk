SWIFT_PATHS := Package.swift Sources Tests iOS/AgentTerm iOS/Tests

# The Swift code is formatted with what comes with Xcode, so only on a Mac.
ifeq ($(UNAME),Darwin)
FORMAT_SWIFT := format-swift
LINT_SWIFT   := lint-swift
endif

format: format-rust $(FORMAT_SWIFT)

lint: lint-rust $(LINT_SWIFT)

format-rust:
	cargo fmt --all

lint-rust: native
	cargo fmt --all --check
	cargo clippy --locked --workspace --all-targets -- -D warnings

ifeq ($(UNAME),Darwin)
format-swift:
	cd client/swift && xcrun swift-format format -i -r $(SWIFT_PATHS)

lint-swift:
	cd client/swift && xcrun swift-format lint --strict --recursive $(SWIFT_PATHS)
else
format-swift lint-swift:
	$(error make $@: needs macOS and Xcode)
endif

ifeq ($(UNAME),Windows)
lint-scripts:
	$(error make $@: needs macOS or Linux with shellcheck)
else
lint-scripts:
	shellcheck scripts/*.sh
endif

.PHONY: format lint format-rust lint-rust format-swift lint-swift lint-scripts
