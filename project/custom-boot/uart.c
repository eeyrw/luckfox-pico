/*
 * RV1106 UART2 (16550-compatible, 32-bit registers, 24 MHz clock).
 * Pinctrl and clock were already set up by the vendor SPL; we only
 * reprogram the UART registers so the demo does not depend on SPL's
 * leftover state.
 */

#include "uart.h"

#define UART2_BASE	0xff4c0000UL
#define UART_REG(n)	(*(volatile unsigned int *)(UART2_BASE + ((n) << 2)))

#define UART_RBR	0
#define UART_THR	0
#define UART_IER	1
#define UART_DLL	0
#define UART_DLH	1
#define UART_FCR	2
#define UART_LCR	3
#define UART_MCR	4
#define UART_LSR	5

#define UART_LCR_DLAB	0x80
#define UART_LCR_8N1	0x03
#define UART_FCR_ENABLE	0x07
#define UART_LSR_THRE	0x20
#define UART_LSR_DR	0x01

void uart_init(void)
{
	UART_REG(UART_IER) = 0;
	UART_REG(UART_LCR) = UART_LCR_DLAB | UART_LCR_8N1;
	UART_REG(UART_DLL) = 13;	/* 24 MHz / (16 * 13) = 115384 */
	UART_REG(UART_DLH) = 0;
	UART_REG(UART_LCR) = UART_LCR_8N1;
	UART_REG(UART_FCR) = UART_FCR_ENABLE;
}

void uart_putc(char c)
{
	while (!(UART_REG(UART_LSR) & UART_LSR_THRE))
		;
	UART_REG(UART_THR) = (unsigned char)c;
}

void uart_puts(const char *s)
{
	while (*s) {
		if (*s == '\n')
			uart_putc('\r');
		uart_putc(*s++);
	}
}

int uart_getc_nonblock(void)
{
	if (!(UART_REG(UART_LSR) & UART_LSR_DR))
		return -1;
	return UART_REG(UART_RBR) & 0xff;
}
