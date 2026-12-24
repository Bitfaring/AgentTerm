HOST_FEATURES := $(if $(filter release,$(CHANNEL)),--features agenttermd/release-channel)

# The libraries the core links, into .native. Nothing is done when they are there.
native:
	@$(NATIVE)

debug: native
	cargo build --locked --workspace

release: native
	cargo build --locked --workspace --release

# make test ARGS="links" runs the tests with that in their name.
test: native
	cargo test --locked --workspace --no-fail-fast $(ARGS)

# Every plugin as a file, and the list of them, in target/market.
market:
	cargo run --locked -p agentterm-market

build-host: native
	cargo build --locked -p agenttermd $(HOST_FEATURES)

release-host: native
	cargo build --locked -p agenttermd --release $(HOST_FEATURES)

run-host: native
	cargo run --locked -p agenttermd $(HOST_FEATURES) -- $(ARGS)

.PHONY: native debug release test market build-host release-host run-host
