ENTRY(_start)

SECTIONS
{
	. = 0x00200000;

	.text : {
		*(.text.start)
		*(.text*)
	}

	.rodata : {
		*(.rodata*)
	}

	.data : {
		*(.data*)
	}

	.bss (NOLOAD) : {
		__bss_start = .;
		*(.bss*)
		*(COMMON)
		__bss_end = .;
	}

	/DISCARD/ : {
		*(.comment)
		*(.note*)
		*(.ARM.attributes)
		*(.ARM.exidx*)
	}
}
