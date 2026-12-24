# Luckfox Pico SDK 开发文档索引

当前示例环境：RV1106 Luckfox Pico Pro Max / SPI NAND / Buildroot。
当前默认目标：`BoardConfig-pro-max-nand-uvc.mk`。

## 开始使用

```bash
./build.sh lunch      # 直接列出 16 个 BoardConfig target 供选择
./build.sh all        # 构建 uboot/kernel/modules/rootfs/media/firmware
# 产物位于 output/boards/<board-id>/image/；output/image 为兼容符号链接
```

- 首次编译、产物说明、烧写和按修改内容增量重建见 [build-and-flash.md](build-and-flash.md)。
- 不重新烧写、在线更新内核/rootfs 及进入 Loader 见 [debug-update.md](debug-update.md)。

## 配置与移植

- [板级配置文件速查](config-files-reference.md)：各层文件、16 个 target、生成配置、patch/overlay。
- [检查最终设备树与配置](inspect-build-output.md)：主机侧查看最终 DTB/config/env、核对镜像与 stamp，以及板端 `/proc` 检查。
- [新增一块板：SDK 移植与配置指南](porting-new-board.md)：新板/新介质/新 feature/新 solution 步骤。
- [应用方案 solution 与 BoardConfig 组合](application-profiles.md)：跨 kernel/DTS/模块/overlay 的方案边界与 hook。
- [设备树与设备树 Overlay](device-tree-overlay.md)：DTS/DTSI、运行时 DTBO。
- [修改内核 defconfig](kernel-defconfig.md)
- [PREEMPT_RT 实时内核移植与验证](preempt-rt.md)
- [修改 Buildroot defconfig](buildroot-defconfig.md)
- [Buildroot 体积分析工具](buildroot-size-profile.md)
- [板级/打包流程与输出目录](build-flow.md)：阶段输入/输出、stage stamp、输出树。
- [编译系统审计与修复记录](build-system-audit.md)：全链路审计、已修复问题、系统性问题重构与当前限制。
- [project/ 目录说明](project-layout.md)
- [sysdrv/ 目录说明](sysdrv-layout.md)
- [media/ 媒体 SDK 说明](../media/README.md)：组件、Buildroot 依赖边界与输出
- [`oem` 分区与 `/oem` 目录说明](oem-notes.md)：OEM 含义、实测占用与保留决定
- [公共/第三方 patch 说明](../project/patches/README.md)

## 应用与调试

- [用户态应用说明](applications.md)：应用包、独立构建/部署、归档列表。
- [UVC 应用试跑指南](uvc-app.md)：UVC 运行、主机验证、延迟/画质排查。
- [摄像头链路 / ISP / MPP 调研](camera-isp-mpp-notes.md)
- [音频栈、波束形成/AI 降噪与 ALSA 说明](audio-notes.md)
- [外部 I2S DAC（PCM5102A）研究与接入步骤](external-i2s-dac-pcm5102.md)
- [FluidSynth 实时合成器（fluidsynth_rt）移植与 RT 测试](fluidsynth-rt.md)
- [RKIVE / RVE 调研与超时排查](ive-rve-notes.md)
- [rk_smart_door 调研与当前平台可行性分析](rk-smart-door.md)
- [踩坑记录](pitfalls.md)

## 记录

- [工程整理 Backlog 与重构记录](backlog.md)
- [SDK 历史更新日志](../UPDATE_LOG_CN.md)
