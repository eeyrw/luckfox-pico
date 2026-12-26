#ifndef CUSTOM_BOOT_UART_H
#define CUSTOM_BOOT_UART_H

void uart_init(void);
void uart_putc(char c);
void uart_puts(const char *s);
int uart_getc_nonblock(void);

#endif
