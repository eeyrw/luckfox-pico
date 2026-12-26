/*
 * Minimal custom bootloader sample.
 *
 * The vendor SPL loads this binary from uboot.img (FIT) to 0x00200000,
 * disables interrupts/caches, and jumps here. Everything is hardcoded:
 * no FDT parsing, no env, no flash access.
 */

.section .text.start
.arm

.global _start
.global _hang
.global _reset

_start:
	/* ARM exception vector table (8 words, 32-byte aligned) */
	b	_reset
	b	_hang
	b	_hang
	b	_hang
	b	_hang
	b	_hang
	b	_hang
	b	_hang

_reset:
	cpsid	aif

	/* SPL's stack is gone after handoff; use our own below 4 MiB. */
	ldr	sp, =0x003ff000

	/* Clear .bss (the raw binary does not contain it). */
	ldr	r0, =__bss_start
	ldr	r1, =__bss_end
	mov	r2, #0
1:
	cmp	r0, r1
	strlo	r2, [r0], #4
	blo	1b

	/* Point VBAR at our vector table. */
	ldr	r0, =_start
	mcr	p15, 0, r0, c12, c0, 0
	dsb
	isb

	bl	main

_hang:
	wfi
	b	_hang
