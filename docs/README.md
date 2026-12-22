# Luckfox Pico SDK 开发文档索引

本目录记录当前 SDK（RV1106 Luckfox Pico Pro Max / SPI NAND / Buildroot）的常用开发流程。

- [快速调试更新（内核/rootfs/fastboot）](debug-update.md)
- [目录与架构说明](project-layout.md)（`project/` 目录、脚本、配置、打包入口）
- [用户态应用说明](applications.md)（`project/app/` 各示例程序与组织现状）
- [uvc_app_tiny 试跑指南](uvc-app.md)
- [摄像头链路 / ISP / MPP / SC3336 调研记录](camera-isp-mpp-notes.md)
- [板级配置 / 设备树 / Patch / Overlay 文件参考](config-files-reference.md)
- [RKIVE / RVE 调研与超时排查记录](ive-rve-notes.md)
- [sysdrv 目录说明](sysdrv-layout.md)（U-Boot/内核/rootfs/驱动/工具链构建）
- [Buildroot defconfig 修改](buildroot-defconfig.md)
- [Buildroot 体积分析工具](buildroot-size-profile.md)
- [SDK 编译与打包流程（输入/输出）](build-flow.md)
- [踩坑记录](pitfalls.md)
- [内核 defconfig 修改](kernel-defconfig.md)
- [设备树与设备树 Overlay](device-tree-overlay.md)
- [编译与烧写](build-and-flash.md)
- [新增一块板：SDK 移植与配置指南](porting-new-board.md)
- [工程整理 Backlog](backlog.md)

## 快速入口

```bash
# 选择板级：RV1106_Luckfox_Pico_Pro_Max + SPI_NAND + Buildroot
./build.sh lunch

# 一键完整编译
./build.sh all

# 只重新打包固件
./build.sh firmware

# 修改 Buildroot 配置
./build.sh buildrootconfig

# 修改内核配置
./build.sh kernelconfig
```

构建完成后固件位于：

```text
output/image/
```

主要产物：

- `output/image/update.img`：完整升级固件，推荐直接用于烧写
- `output/image/download.bin`：Loader
- `output/image/uboot.img`
- `output/image/boot.img`：内核 + DTB + resource
- `output/image/rootfs.img`：rootfs 分区镜像
- `output/image/oem.img`：应用/媒体库分区镜像
- `output/image/userdata.img`：userdata 分区镜像
