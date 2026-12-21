/*
 * rk-reboot - reboot Rockchip Linux into a named reboot mode.
 *
 * BusyBox's reboot applet ignores an extra mode argument, while the Rockchip
 * kernel registers a syscon-reboot-mode driver on RV1106 GRF OS_REG 0xFF020200.
 * Passing the mode through the Linux RESTART2 reboot syscall lets the kernel
 * write the matching magic and the next boot stage enter Loader/Rockusb mode.
 *
 * Examples:
 *   rk-reboot                 # default: loader (Rockusb download mode)
 *   rk-reboot loader
 *   rk-reboot normal
 *   rk-reboot recovery
 */
#include <errno.h>
#include <linux/reboot.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/syscall.h>
#include <unistd.h>

static const char *const supported_modes[] = {
	"loader",
	"bootloader",
	"recovery",
	"fastboot",
	"normal",
	"charge",
	"ums",
	"panic",
	"watchdog",
	NULL,
};

static int mode_is_supported(const char *mode)
{
	int i;

	for (i = 0; supported_modes[i]; i++) {
		if (strcmp(mode, supported_modes[i]) == 0)
			return 1;
	}
	return 0;
}

static void usage(FILE *out, const char *prog)
{
	fprintf(out,
		"Usage: %s [loader|bootloader|recovery|fastboot|normal|charge|ums|panic|watchdog]\n"
		"\n"
		"Default mode is 'loader' (Rockchip Loader/Rockusb download mode).\n"
		"This uses the kernel RESTART2 reboot syscall and requires the\n"
		"syscon-reboot-mode node in the board DTS (present on RV1106).\n",
		prog);
}

int main(int argc, char **argv)
{
	const char *mode = "loader";

	if (argc > 1) {
		if (strcmp(argv[1], "-h") == 0 || strcmp(argv[1], "--help") == 0) {
			usage(stdout, argv[0]);
			return 0;
		}
		mode = argv[1];
	}
	if (argc > 2) {
		usage(stderr, argv[0]);
		return 2;
	}
	if (!mode_is_supported(mode)) {
		fprintf(stderr, "%s: unsupported reboot mode '%s'\n", argv[0], mode);
		usage(stderr, argv[0]);
		return 2;
	}

	sync();
	if (syscall(SYS_reboot, LINUX_REBOOT_MAGIC1, LINUX_REBOOT_MAGIC2,
		    LINUX_REBOOT_CMD_RESTART2, mode) < 0) {
		perror("reboot");
		return 1;
	}

	/* The successful syscall does not return. */
	return 0;
}
