# Report the configured host sources and flags without shell evaluation.
# CMake generates dependency files for the objects it compiles.
DEPFLAGS =
.PHONY: cmake-settings
cmake-settings:
	$(info C_SOURCES=$(strip $(VMLIMIT_OBJ:.o=.c) $(base_obj:.o=.c) $(otherobj:.o=.c)))
	$(info OBJC_SOURCES=$(strip $(NS_OBJC_OBJ:.o=.m)))
	$(info C_OPTIONS=$(strip $(filter -std=%,$(CC)) $(CPPFLAGS) $(ALL_CFLAGS) $(PROFILING_CFLAGS)))
	$(info OBJC_OPTIONS=$(strip $(filter -std=%,$(CC)) $(CPPFLAGS) $(ALL_OBJC_CFLAGS) $(PROFILING_CFLAGS)))
	$(info HOST_LDFLAGS=$(strip $(TEMACS_LDFLAGS) $(LDFLAGS)))
	$(info HOST_LIBS=$(strip $(LIBES)))
	$(info HOST_PDUMPER=$(HAVE_PDUMPER))
	$(info HOST_CODESIGN=$(DO_CODESIGN))
	$(info HOST_BUNDLE=$(filter ns-app,$(OTHER_FILES)))
	$(info DOC_OBJECTS=$(strip $(doc_obj)))
	$(info MACHINE_OBJECTS=$(strip $(SOME_MACHINE_OBJECTS)))
	$(info BUILD_OBJECTS=$(strip $(ALLOBJS)))
	$(info HOST_CHECK_STRUCTS=$(CHECK_STRUCTS))
	$(info STRUCT_HEADERS=$(strip $(dmpstruct_headers)))
	$(info HOST_AWK=$(AWK))
	$(info HOST_BUILD_DETAILS=$(BUILD_DETAILS))
	$(info HOST_DUMPING=$(DUMPING))
	$(info HOST_NATIVE_COMP=$(HAVE_NATIVE_COMP))
	$(info HOST_SYSTEM=$(SYSTEM_TYPE))
	@true

# CMake builds both executables and drives loadup.el.  Keep the dependency
# rules for generated Unicode data and preloaded bytecode in one place.
.PHONY: cmake-charsets cmake-compile-first
cmake-charsets: $(charsets) $(charscript) $(emoji-zwj)

cmake-compile-first:
	ANCIENT=yes $(MAKE) -C ../lisp compile-first EMACS="$(bootstrap_exe)"
	$(MAKE) -C ../lisp compile-first EMACS="$(bootstrap_exe)"

# The xterm driver is loaded after startup, outside the preloaded list.
# Keep its bytecode in sync with the dumped palette implementation.
cmake-lisp.stamp: $(lispsource)/term/xterm.elc $(abs_top_builddir)/src/lisp.mk $(lisp) \
  $(lispsource)/international/charprop.el $(lispsource)/loaddefs.elc $(charsets)
	@touch $@
