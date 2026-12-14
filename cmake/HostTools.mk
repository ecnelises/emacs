# Print the configured host tool selection and target-specific link inputs.
.PHONY: cmake-tools
cmake-tools:
	$(info TOOLS=$(strip $(EXE_FILES)))
	$(info TOOL_FLAGS=$(strip $(filter -std=%,$(CC)) $(CPP_CFLAGS)))
	$(info TOOL_LDFLAGS=$(strip $(LDFLAGS) $(PROFILING_CFLAGS)))
	$(info TOOL_LIBS=$(strip $(LIBS_SYSTEM)))
	$(info ETAGS_LIBS=$(strip $(LIBS_ETAGS)))
	$(info CLIENT_LIBS=$(strip $(EUIDACCESS_LIBGEN) $(FILE_HAS_ACL_LIB) $(LIBS_ECLIENT)))
	$(info MAIL_FLAGS=$(strip $(MOVE_FLAGS)))
	$(info MAIL_LIBS=$(strip $(LIBS_MOVE)))
	$(info GAME_DIR=$(gamedir))
	@true
