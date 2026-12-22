#!/bin/bash
# Compatibility wrapper. Layered configuration lives in project/targets/BoardConfig-EMMC-Busybox-RV1106_Luckfox_Pico_Ultra-IPC_FASTBOOT.mk.
source "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/../../targets/BoardConfig-EMMC-Busybox-RV1106_Luckfox_Pico_Ultra-IPC_FASTBOOT.mk"
