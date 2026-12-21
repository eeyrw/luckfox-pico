# Shared GNU Make definitions for sysdrv/media/app sub-projects.

C_BLACK  = \e[30;1m
C_RED    = \e[31;1m
C_GREEN  = \e[32;1m
C_YELLOW = \e[33;1m
C_BLUE   = \e[34;1m
C_PURPLE = \e[35;1m
C_CYAN   = \e[36;1m
C_WHITE  = \e[37;1m
C_NORMAL = \033[0m

# Canonical job count: build.sh exports RK_JOBS, direct make derives it from
# the host CPU count once here so every sub-project sees the same value.
ifeq ($(RK_JOBS),)
RK_JOBS := $(shell getconf _NPROCESSORS_ONLN 2>/dev/null || echo 6)
endif
ifeq ($(RK_JOBS),0)
RK_JOBS := 6
endif
export RK_JOBS
