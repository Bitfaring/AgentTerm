# The released app has a Makefile of its own: make apple-test, make apple-run, make apple-help.
ifeq ($(UNAME),Darwin)
apple-%:
	$(MAKE) -C client/apple $*
else
apple-%:
	$(error make $@: needs macOS and Xcode)
endif
