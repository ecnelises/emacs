# Read the configured install layout from the top-level Makefile.
.PHONY: cmake-destinations
cmake-destinations:
	$(info BIN_DESTDIR=$(BIN_DESTDIR))
	$(info ELN_DESTDIR=$(ELN_DESTDIR))
	@true
