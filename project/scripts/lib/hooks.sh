# shellcheck shell=bash
# Build/package hook discovery and execution with explicit hook context.
# Sourced by project/build.sh.

function __board_hook_path() {
	local hook=$1
	[ -n "$hook" ] || return 1
	case "$hook" in
	/*)
		printf '%s\n' "$hook"
		;;
	*/*)
		printf '%s/%s\n' "$PROJECT_TOP_DIR" "$hook"
		;;
	*)
		printf '%s/rootfs/scripts/%s\n' "$PROJECT_TOP_DIR" "$hook"
		;;
	esac
}


# Prefer a solution's conventional hook when no explicit BoardConfig hook is
# set: solutions/<name>/hooks/<phase>-<boot_medium>.sh, then hooks/<phase>.sh.
function __solution_hook_path() {
	local phase=$1 name path candidate
	for name in ${RK_SOLUTION_NAMES:-}; do
		for candidate in "hooks/$phase-${RK_BOOT_MEDIUM}.sh" "hooks/$phase.sh"; do
			path="$PROJECT_TOP_DIR/solutions/$name/$candidate"
			if [ -f "$path" ]; then
				printf '%s\n' "$path"
				return 0
			fi
		done
	done
	return 1
}


# Execute one hook with an explicit minimal environment. Extra KEY=VALUE
# arguments are appended and override the default context when repeated.
function __run_hook_path() {
	local phase=$1 path=$2
	local -a env_args=()
	local var
	shift 2

	# Inherit the exported board/solution configuration so hooks can consume
	# new RK_*/LF_* options without updating a hand-maintained allowlist.
	for var in $(compgen -e); do
		case "$var" in
		RK_* | LF_*) env_args+=("$var=${!var}") ;;
		esac
	done

	env_args+=(
		PATH="$PATH"
		LC_ALL="${LC_ALL:-C}"
		HOOK_PHASE="$phase"
		HOOK_BOARD_ID="${RK_BOARD_ID:-}"
		HOOK_BOOT_MEDIUM="${RK_BOOT_MEDIUM:-}"
		HOOK_PROJECT_DIR="${PROJECT_TOP_DIR:-}"
		HOOK_OUTPUT_DIR="${RK_PROJECT_OUTPUT:-}"
		HOOK_OUTPUT_IMAGE="${RK_PROJECT_OUTPUT_IMAGE:-}"
		HOOK_STAGE_ROOTFS="${RK_PROJECT_PACKAGE_ROOTFS_DIR:-}"
		HOOK_STAGE_OEM="${RK_PROJECT_PACKAGE_OEM_DIR:-}"
		HOOK_STAGE_USERDATA="${RK_PROJECT_PACKAGE_USERDATA_DIR:-}"
		HOOK_STAGE_BOOT="${RK_PROJECT_PATH_BOARD_BIN:-}"
		HOOK_CHIP="${RK_CHIP:-}"
		HOOK_ARCH="${RK_ARCH:-}"
		HOOK_KERNEL_DTS="${RK_KERNEL_DTS:-}"
		HOOK_PC_TOOLS_DIR="${RK_PROJECT_PATH_PC_TOOLS:-}"
		HOOK_MEDIA_DIR="${RK_PROJECT_PATH_MEDIA:-}"
		HOOK_SYSDRV_WORK_DIR="${RK_PROJECT_PATH_SYSDRV:-}"
		HOOK_FASTBOOT_DIR="${RK_PROJECT_PATH_FASTBOOT:-}"
		HOOK_RAMDISK_DIR="${RK_PROJECT_PATH_RAMDISK:-}"
		HOOK_RAMDISK_TINY_ROOTFS="${RK_PROJECT_PATH_RAMDISK_TINY_ROOTFS:-}"
		HOOK_BUILD_APP_TO_OEM_PARTITION="${RK_BUILD_APP_TO_OEM_PARTITION:-n}"
		RK_BOARD_ID="${RK_BOARD_ID:-}"
		RK_BOOT_MEDIUM="${RK_BOOT_MEDIUM:-}"
		RK_PROJECT_OUTPUT_IMAGE="${RK_PROJECT_OUTPUT_IMAGE:-}"
		RK_PROJECT_PACKAGE_ROOTFS_DIR="${RK_PROJECT_PACKAGE_ROOTFS_DIR:-}"
		RK_PROJECT_PACKAGE_OEM_DIR="${RK_PROJECT_PACKAGE_OEM_DIR:-}"
		RK_PROJECT_PACKAGE_USERDATA_DIR="${RK_PROJECT_PACKAGE_USERDATA_DIR:-}"
		RK_PROJECT_PATH_MEDIA="${RK_PROJECT_PATH_MEDIA:-}"
		RK_PROJECT_PATH_SYSDRV="${RK_PROJECT_PATH_SYSDRV:-}"
	)
	env -i "${env_args[@]}" "$@" bash "$path"
}


# Run a build/package hook (explicit BoardConfig hook, else discovered solution
# hook). Missing hooks are a no-op.
function run_hook_script() {
	local phase=$1 hook=$2 path
	shift 2
	if [ -n "$hook" ]; then
		path=$(__board_hook_path "$hook") || {
			msg_error "Invalid hook path for phase '$phase': $hook"
			return 1
		}
		case "$path" in
		/*) ;;
		*) path="$PROJECT_TOP_DIR/$path" ;;
		esac
		if [ ! -f "$path" ]; then
			msg_error "Hook script not found for phase '$phase': $path"
			return 1
		fi
	else
		path=$(__solution_hook_path "$phase") || return 0
	fi
	__run_hook_path "$phase" "$path" "$@"
}


# Run a discovered solution hook. Returns 127 when no solution provides it so
# callers can implement a generic fallback.
function run_solution_hook() {
	local phase=$1 path
	shift
	path=$(__solution_hook_path "$phase") || return 127
	__run_hook_path "$phase" "$path" "$@"
}

