# Report the configured host sources and flags without shell evaluation.
# CMake generates dependency files for the objects it compiles.
DEPFLAGS =
.PHONY: cmake-settings cmake-headers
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
	@true

cmake-headers: globals.h buildobj.h $(if $(filter true,$(CHECK_STRUCTS)),dmpstruct.h)
