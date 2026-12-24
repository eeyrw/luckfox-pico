# Project-specific packages live under package/<pkg>/ alongside the
# standard SDK customizations in configs/ and patches/.
include $(sort $(wildcard $(BR2_EXTERNAL_LUCKFOX_PATH)/package/*/*.mk))
