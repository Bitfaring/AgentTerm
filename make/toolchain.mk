COMMA := ,
ARGS  ?=

# dev is "AgentTerm Dev", release is AgentTerm itself. The two never share anything.
CHANNEL ?= dev
ifeq ($(filter dev release,$(CHANNEL)),)
$(error CHANNEL is dev or release)
endif
export CHANNEL

ifeq ($(OS),Windows_NT)
SHELL := cmd.exe
.SHELLFLAGS := /c

UNAME      := Windows
POWERSHELL := powershell -NoProfile -ExecutionPolicy Bypass
BOOTSTRAP  := $(POWERSHELL) -File scripts\bootstrap.ps1
NATIVE     := $(POWERSHELL) -File scripts\fetch-native.ps1
HELPCAT    := type make\help.txt
RMDIST     := if exist dist rmdir /s /q dist
# As Cargo has it, to build elsewhere while the program in target/ runs.
TARGET_DIR := $(subst /,\,$(or $(CARGO_TARGET_DIR),target))
else
UNAME      := $(shell uname -s)
BOOTSTRAP  := scripts/bootstrap.sh
NATIVE     := scripts/fetch-native.sh
HELPCAT    := cat make/help.txt
RMDIST     := rm -rf dist
endif

# features <package of the app>: the host and the app are built for the same channel.
features = $(if $(filter release,$(CHANNEL)),--features agenttermd/release-channel$(COMMA)$(1)/release-channel)
