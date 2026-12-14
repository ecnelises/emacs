# Give ALL_CFLAGS a normal source as $<. With an empty prerequisite the
# e-*.c test in lib/Makefile.in would incorrectly enable -Demacs.
DEPFLAGS =
.PHONY: cmake-gnulib cmake-gnulib-headers
cmake-gnulib: $(srcdir)/fingerprint.c
	$(info GL_SOURCES=$(strip $(libgnu_a_OBJECTS:.o=.c)))
	$(info GL_FLAGS=$(strip $(filter -std=%,$(CC)) $(CPPFLAGS) $(ALL_CFLAGS)))
	$(info GL_HEADERS=$(strip $(BUILT_SOURCES)))
	@true

cmake-gnulib-headers: $(BUILT_SOURCES)
