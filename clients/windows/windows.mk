# What `make` does on Windows, where the Makefile includes this instead of the Mac's targets.
# Each recipe is one plain command: GNU make runs it whether or not there is an `sh` on the PATH.

TASK := powershell -NoProfile -ExecutionPolicy Bypass -File clients/windows/scripts/tasks.ps1
BUILD := powershell -NoProfile -ExecutionPolicy Bypass -File clients/windows/scripts/build.ps1
MAC_ONLY := bump format lint quality check test-ios test-all run-ios pair-ios run-all bundle release-check release-mac release-ios \
        release store-metadata store-screenshots announce cask reset-permissions

.PHONY: help version build test run stop build-release clean $(MAC_ONLY)

help: ## List what can be made
	@$(TASK) help

version: ## Print the version
	@$(TASK) version

build: ## Build the app and the host (AgentTerm Dev)
	@$(BUILD) -SkipTests

test: ## Build, and run the tests
	@$(BUILD)

run: build ## Build and open the app (AgentTerm Dev)
	@$(TASK) run

stop: ## Stop AgentTerm Dev's host, which ends its sessions
	@$(TASK) stop

build-release: ## Build with the released app's name, port and data folder
	@$(BUILD) -Channel release -SkipTests

clean: ## Remove the build output
	@$(TASK) clean

$(MAC_ONLY):
	@$(TASK) needs-mac $@
