/*
 * Minimal custom bootloader sample for Luckfox Pico (RV1106).
 *
 * Hardcoded proof-of-concept: prints over UART2 and offers a tiny
 * interactive shell so both TX and RX can be verified. It intentionally
 * does not boot Linux yet.
 */

#include "uart.h"

typedef unsigned int u32;

#define BOOT_MODE_REG		0xff020200
#define BOOT_BROM_DOWNLOAD	0xef08a53c
#define BOOT_NORMAL		0x5242c300
#define CRU_GLB_SRST_FST	0xff3b0c08
#define CRU_RESET_MAGIC		0xfdb9

static void print_hex32(u32 v)
{
	char buf[11];
	int i;

	buf[0] = '0';
	buf[1] = 'x';
	for (i = 0; i < 8; i++) {
		unsigned int nib = (v >> (28 - i * 4)) & 0xf;
		buf[2 + i] = nib < 10 ? ('0' + nib) : ('a' + nib - 10);
	}
	buf[10] = '\0';
	uart_puts(buf);
}

static int str_eq(const char *a, const char *b)
{
	while (*a && *a == *b) {
		a++;
		b++;
	}
	return *a == *b;
}

static void do_reset(u32 mode)
{
	*(volatile u32 *)BOOT_MODE_REG = mode;
	__asm__ volatile("dsb" ::: "memory");
	*(volatile u32 *)CRU_GLB_SRST_FST = CRU_RESET_MAGIC;
	for (;;)
		;
}

static void print_help(void)
{
	uart_puts("\ncommands:\n"
		  "  h, help   show this help\n"
		  "  i, info   show hardcoded boot info\n"
		  "  x, dump   dump first bytes at 0x00200000\n"
		  "  b, brom   reboot into BootROM/Maskrom USB download\n"
		  "  r, reset  normal reboot (SPL -> this payload again)\n");
}

static void print_info(void)
{
	uart_puts("load address : 0x00200000\n");
	uart_puts("uart2 base   : 0xff4c0000 (115200 8N1)\n");
	uart_puts("boot mode reg: ");
	print_hex32(*(volatile u32 *)BOOT_MODE_REG);
	uart_puts("\n");
	uart_puts("build        : " __DATE__ " " __TIME__ "\n");
}

static void print_dump(void)
{
	volatile const u32 *p = (volatile const u32 *)0x00200000;
	int i;

	for (i = 0; i < 8; i++) {
		print_hex32(p[i]);
		uart_puts(i == 7 ? "\n" : " ");
	}
}

static void handle_command(const char *line)
{
	if (!line[0])
		;
	else if (str_eq(line, "h") || str_eq(line, "help"))
		print_help();
	else if (str_eq(line, "i") || str_eq(line, "info"))
		print_info();
	else if (str_eq(line, "x") || str_eq(line, "dump"))
		print_dump();
	else if (str_eq(line, "b") || str_eq(line, "brom")) {
		uart_puts("rebooting to BootROM/Maskrom...\n");
		do_reset(BOOT_BROM_DOWNLOAD);
	} else if (str_eq(line, "r") || str_eq(line, "reset")) {
		uart_puts("rebooting...\n");
		do_reset(BOOT_NORMAL);
	} else {
		uart_puts("unknown command: ");
		uart_puts(line);
		uart_puts(" (try 'h')\n");
	}
}

int main(void)
{
	char line[32];
	int len = 0;

	uart_init();

	uart_puts("\n\n"
		  "========================================\n"
		  "  custom-boot sample on Luckfox RV1106\n"
		  "  loaded by vendor SPL at 0x00200000\n"
		  "========================================\n"
		  "[OK] UART2 works from custom code\n"
		  "type 'h' for commands\n"
		  "cboot> ");

	for (;;) {
		int c = uart_getc_nonblock();

		if (c < 0)
			continue;

		if (c == '\r' || c == '\n') {
			uart_puts("\n");
			line[len] = '\0';
			handle_command(line);
			len = 0;
			uart_puts("cboot> ");
		} else if (c == 0x7f || c == '\b') {
			if (len > 0) {
				len--;
				uart_puts("\b \b");
			}
		} else if (c >= 0x20 && c < 0x7f) {
			if (len < (int)sizeof(line) - 1) {
				line[len++] = (char)c;
				uart_putc((char)c);
			}
		}
	}
}
