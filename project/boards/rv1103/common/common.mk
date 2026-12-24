# RV1103 shares the RV1106 family arch/chip-token/toolchain defaults.
# Keep the canonical values in the RV1106 common file so the two SoC families
# cannot drift (RK_CHIP intentionally remains rv1106 for media/chip tokens).
source "$(dirname "${BASH_SOURCE[0]}")/../../rv1106/common/common.mk"
