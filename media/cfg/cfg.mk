#
# Media component default switches.
#
# BoardConfig may override any switch by exporting CONFIG_xxx=y|n before the
# generated output/config/board.mk is loaded. Values here use ?= so board
# settings and command-line overrides take precedence.
#
CONFIG_RK_CHIP ?= rv1106
CONFIG_RK_MEDIA_CROSS ?= arm-rockchip830-linux-uclibcgnueabihf

#------------------------------------------------
# Enable libdrm
CONFIG_LIBDRM ?= y

#------------------------------------------------
# Rockchip's MPP(Multimedia Processing Platform)
#
# Enable MPP Build
CONFIG_RK_MPP ?= y
# Rockchip MPP use drm allocator
CONFIG_RK_MPP_ALLOCATOR_DRM ?= n
# Install test programs
CONFIG_RK_MPP_TESTS ?= y

#------------------------------------------------
# Rockchip's RKAIQ(Rockchip Auto Image Quality)
#
# Enable RKAIQ Build
CONFIG_RK_RKAIQ ?= y
# ISP Hardware version
CONFIG_RK_ISP_HW_VERSION_V32 ?= y
# ISP build demo
CONFIG_RK_ISP_BUILD_DEMO ?= y

#------------------------------------------------
# Rockchip's RGA2 (Raster Graphic Acceleration)
#
# Enable RGA2 Build
CONFIG_RK_RGA2 ?= y
# RGA2 build with libdrm
CONFIG_RK_RGA2_USE_LIBDRM ?= n

#------------------------------------------------
# Rockchip's common algorithm
#
# Enable common_algorithm Build
CONFIG_RK_COMMON_ALGORITHM ?= y

#------------------------------------------------
# Rockchip's rockit
#
# Enable Rockit Build
CONFIG_RK_ROCKIT ?= y

#------------------------------------------------
# Rockchip's iva
#
# Enable iva Build
CONFIG_RK_IVA ?= y

#------------------------------------------------
# Rockchip's ive
#
# Enable ive Build
CONFIG_RK_IVE ?= y

#------------------------------------------------
# Rockchip's hardware crypto
#
# Enable librkcrypto Build
CONFIG_RK_CRYPTO ?= n

# Enable alsa-lib (optional)
CONFIG_ALSA_LIB ?= n

# Enable libv4l (optional)
CONFIG_LIBV4L ?= n

#------------------------------------------------
# Rockchip's avs
#
# Enable avs Build
CONFIG_RK_AVS ?= y

#------------------------------------------------
# Rockchip's auto
#
# Enable auto Build
CONFIG_RK_ROCKAUTO ?= y

export CONFIG_RK_CHIP CONFIG_RK_MEDIA_CROSS
export CONFIG_LIBDRM
export CONFIG_RK_MPP CONFIG_RK_MPP_ALLOCATOR_DRM CONFIG_RK_MPP_TESTS
export CONFIG_RK_RKAIQ CONFIG_RK_ISP_HW_VERSION_V32 CONFIG_RK_ISP_BUILD_DEMO
export CONFIG_RK_RGA2 CONFIG_RK_RGA2_USE_LIBDRM
export CONFIG_RK_COMMON_ALGORITHM
export CONFIG_RK_ROCKIT CONFIG_RK_IVA CONFIG_RK_IVE CONFIG_RK_CRYPTO
export CONFIG_ALSA_LIB CONFIG_LIBV4L
export CONFIG_RK_AVS CONFIG_RK_ROCKAUTO
