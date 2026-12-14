# Read the configured editor flags without emitting objects or dependency files.
ifeq ($(AUDIT_STRICT),ON)
AUDIT_FLAGS = -Xclang -plugin-arg-emacs-gc -Xclang strict
endif

.PHONY: gc-audit
gc-audit: DEPFLAGS =
gc-audit:
	"$(AUDIT_CLANG)" -fsyntax-only -fplugin="$(AUDIT_PLUGIN)" \
	  $(filter -std=%,$(CC)) $(CPPFLAGS) $(EMACS_CFLAGS) $(CFLAGS) \
	  $(AUDIT_FLAGS) -DEMACS_CORE $(addprefix $(srcdir)/,$(AUDIT_FILES))
