# Shared copy/package macros used by sysdrv/media/app Makefile.param files.
# Included from project/mk/common.mk.

# $(1) destination folder
# $(2) source dir(s) or file(s)
# $(3) SELF: copy directory itself; empty: copy directory contents
define __MAROC_COPY_PKG_TO_OUTPUT
@dir_out='$(strip $(1))'; \
cpflag='$(strip $(3))'; \
if [ -n "$$dir_out" ]; then \
	echo -e "\n\n$(C_GREEN) [INSTALL] $(2) \n    TO \t    $$dir_out $(C_NORMAL)\n\n" ;\
	mkdir -p "$$dir_out"; \
	for item in $(2); do \
		if [ -d "$$item" ] && [ -z "$$cpflag" ]; then cp -raf "$$item"/* "$$dir_out"; \
		elif [ -d "$$item" ] && [ "$$cpflag" = "SELF" ]; then cp -arf "$$item" "$$dir_out"; \
		elif [ -f "$$item" ]; then cp -af "$$item" "$$dir_out"; \
		fi; \
	done; \
fi
endef

define MAROC_COPY_PKG_TO_SYSDRV_OUTPUT
$(call __MAROC_COPY_PKG_TO_OUTPUT,$(1),$(2),$(3))
endef

define MAROC_COPY_PKG_TO_MEDIA_OUTPUT
$(call __MAROC_COPY_PKG_TO_OUTPUT,$(1),$(2),$(3))
endef

define MAROC_COPY_PKG_TO_APP_OUTPUT
$(call __MAROC_COPY_PKG_TO_OUTPUT,$(1),$(2),$(3))
endef

# Stripping helpers shared by sysdrv/media/app.
# Caller sets:
#   MAROC_STRIP_CROSS       cross compiler prefix (without -strip)
#   MAROC_STRIP_FLAGS       optional extra strip flags (e.g. --strip-debug)
#   MAROC_STRIP_REMOVE_META non-empty to remove lib*.la/pkgconfig first (media)
define MAROC_STRIP_DEBUG_SYMBOL
@(target_dir=$(strip $(1)); \
test ! -d "$$target_dir" || ( \
	$(if $(MAROC_STRIP_REMOVE_META),find "$$target_dir" -name 'lib*.la' -exec rm -rf {} \; ; rm -rf `find "$$target_dir" -name pkgconfig`; )\
	find "$$target_dir" -type f \( -perm /111 -o -name '*.so*' \) \
		-not \( -name 'libpthread*.so*' -o -name 'ld-*.so*' -o -name '*.ko' \) -print0 | \
		xargs -0 $(MAROC_STRIP_CROSS)-strip $(MAROC_STRIP_FLAGS) 2>/dev/null || true ); )
endef

# $(1) package root, $(2) package name, $(3) package output dir.
# Caller sets MAROC_PKG_CHIP / MAROC_PKG_CROSS.
define MAROC_PKG_RELEASE
@(pkg_path=$(strip $(1)/$(strip $(3))); \
pkg_src=$(strip $(1)/$(strip $(2))); \
pkg_dst=$(strip $(1)/release_$(strip $(2))_$(MAROC_PKG_CHIP)_$(MAROC_PKG_CROSS)); \
test ! -d $$pkg_path || test ! -d $$pkg_src/.git || (\
	rm -rf $$pkg_dst; \
	mkdir -p $$pkg_dst; \
	cp -rfa $$pkg_path/* $$pkg_dst/; \
	git --git-dir=$$pkg_src/.git log -1 > $$pkg_dst/release_version.txt; \
	););
endef

define MAROC_PKG_CHECK_PREBUILT
@(pkg_path=$(strip $(1)/$(strip $(3))); \
pkg_src=$(strip $(1)/$(strip $(2))); \
pkg_dst=$(strip $(1)/release_$(strip $(2))_$(MAROC_PKG_CHIP)_$(MAROC_PKG_CROSS)); \
test -d $$pkg_src && echo "Found $$pkg_src source to build" || \
	test ! -d $$pkg_dst || (\
	echo "Start to release $$pkg_dst"; \
	mkdir -p $$pkg_path; \
	cp -rfa $$pkg_dst/* $$pkg_path/; \
););
endef
