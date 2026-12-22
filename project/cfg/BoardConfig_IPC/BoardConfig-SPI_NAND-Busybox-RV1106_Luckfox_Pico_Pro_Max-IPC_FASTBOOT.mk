#!/bin/bash
# Compatibility wrapper. Layered configuration lives in project/targets/BoardConfig-SPI_NAND-Busybox-RV1106_Luckfox_Pico_Pro_Max-IPC_FASTBOOT.mk.
source "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/../../targets/BoardConfig-SPI_NAND-Busybox-RV1106_Luckfox_Pico_Pro_Max-IPC_FASTBOOT.mk"
