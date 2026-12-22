#!/bin/bash
# Compatibility wrapper. Layered configuration lives in project/targets/BoardConfig-EMMC-Buildroot-RV1106_Luckfox_Pico_Ultra-IPC.mk.
source "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/../../targets/BoardConfig-EMMC-Buildroot-RV1106_Luckfox_Pico_Ultra-IPC.mk"
