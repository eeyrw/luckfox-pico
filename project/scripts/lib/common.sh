# shellcheck shell=bash
# Common helpers sourced by project/build.sh

unset_board_config() {
	local var
	for var in $(compgen -e); do
		case "$var" in
		RK_* | LF_*) unset "$var" ;;
		esac
	done
}

C_BLACK="\e[30;1m"
C_RED="\e[31;1m"
C_GREEN="\e[32;1m"
C_YELLOW="\e[33;1m"
C_BLUE="\e[34;1m"
C_PURPLE="\e[35;1m"
C_CYAN="\e[36;1m"
C_WHITE="\e[37;1m"
C_NORMAL="\033[0m"

function msg_info() {
	echo -e "${C_GREEN}[$(basename $0):info] $1${C_NORMAL}"
}


function msg_warn() {
	echo -e "${C_YELLOW}[$(basename $0):warn] $1${C_NORMAL}"
}


function msg_error() {
	echo -e "${C_RED}[$(basename $0):error] $1${C_NORMAL}"
}


err_handler() {
	ret=$?
	[ "$ret" -eq 0 ] && return

	msg_error "Running ${FUNCNAME[1]} failed!"
	msg_error "exit code $ret from line ${BASH_LINENO[0]}:"
	msg_info "    $BASH_COMMAND"
	exit $ret
}


function finish_build() {
	msg_info "Running ${FUNCNAME[1]} succeeded."
	cd $PROJECT_TOP_DIR
}


function check_config() {
	local var missing=""
	for var in "$@"; do
		[[ -n "${!var:-}" ]] || missing="$missing $var"
	done

	[[ -z "$missing" ]] && return 0

	msg_info "Skipping ${FUNCNAME[1]} for missing configs:$missing."
	return 1
}

