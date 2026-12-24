# 修改 Buildroot 配置（defconfig 与 fragment）

> **读前提示**：这篇讲如何增删 Buildroot 软件包、修改 rootfs 配置。第一次使用请先读
> [入门指南](../getting-started/README.md) 和 [配置系统入门](configuration.md)。
> 最重要的原则：**不要直接修改解压后的 Buildroot 源码树**；配置放 `project/buildroot/`，
> 修改后重建 `rootfs` 和 `firmware`，最终是否生效看构建树的 `.config` 和 `stage/rootfs`。

当前 Buildroot 版本为 **2025.02.21 LTS**（版本唯一来源是
`project/mk/versions.mk` 的 `BUILDROOT_VERSION`，`build.sh` 与 `sysdrv/mk/config.mk`
都从这里派生），采用 `BR2_EXTERNAL` 模式（目录 `project/buildroot/`），不要把配置和
补丁写进解压后的 Buildroot 源码树。

## 1. 文件位置与选择

target 通过 `RK_BUILDROOT_DEFCONFIG` 选择 defconfig：

```bash
export RK_BUILDROOT_DEFCONFIG=luckfox_pico_defconfig
```

实际文件：

```text
project/buildroot/configs/luckfox_pico_defconfig
project/buildroot/configs/luckfox_pico_w_defconfig
project/buildroot/configs/luckfox_pico_slim_defconfig
```

| 板型 | 默认 defconfig |
| --- | --- |
| Pico Pro Max / Plus / Mini / WebBee 等普通板 | `luckfox_pico_defconfig` |
| Ultra / Pi / 86Panel / Zero 等带屏幕/音频板 | `luckfox_pico_w_defconfig` |

## 2. 使用 menuconfig 修改（推荐）

```bash
./build.sh lunch      # 选择 BoardConfig target（默认 pro-max-nand-uvc）
./build.sh buildrootconfig
```

流程：加载当前 target 对应 defconfig → 打开 menuconfig → 保存退出；`build.sh` 生成
savedefconfig 并写回 `project/buildroot/configs/<defconfig>`。

注意：`output/boards/<board-id>/build/buildroot/buildroot-2025.02.21/.config` 只是
当前板临时构建配置，不是长期配置来源。每次 menuconfig 都从 defconfig 重新开始，必须
完成保存流程。

## 3. 直接编辑 defconfig

```conf
# 启用软件包
BR2_PACKAGE_FOO=y

# 关闭软件包
# BR2_PACKAGE_BAR is not set

# 修改 root 密码
BR2_TARGET_GENERIC_ROOT_PASSWD="luckfox"
```

基础 `luckfox_pico_defconfig` 不再包含 Python/Python 包，也不内置
`fluidsynth_rt` 专用的 `BR2_PACKAGE_LIBGLIB2`；solution 专属依赖由该方案提供
Buildroot fragment，例如 `project/solutions/audio_rt/buildroot/libglib2.config`
通过 `solution_add_buildroot_fragment "buildroot/libglib2.config"` 声明，构建时
在 defconfig 后合并并执行 `olddefconfig`。基础 `luckfox_pico_w_defconfig`/slim
配置保持原有产品族差异。如新增应用依赖通用库，优先按此处方式加入 Buildroot，
不要把通用库 vendored 到应用或 `media/`。

### 3.1 板级/存储/rootfs fragment

除 solution fragment 外，profile 可通过 `project_add_buildroot_fragment`
追加 `project/` 相对的 fragment（变量 `RK_BUILDROOT_FRAGMENTS`）：

```text
project/buildroot/configs/fragments/base-tools.config   # Buildroot rootfs 通用工具（eudev/dosfstools/luckfox-toolkits）
project/buildroot/configs/fragments/mtd-utils.config    # NAND/NOR 存储相关工具（mtd-utils）
project/buildroot/configs/fragments/gdb.config          # gdb/gdbserver（默认启用，RK_ENABLE_GDB!=n）
project/buildroot/configs/fragments/android-tools.config # adbd（默认启用，RK_ENABLE_ADBD!=n）
project/buildroot/configs/fragments/memtester.config    # memtester（RK_ENABLE_ROCKCHIP_TEST=y）
project/buildroot/configs/fragments/rockchip-test.config # rockchip_test 脚本 + stressapptest（RK_ENABLE_ROCKCHIP_TEST=y）
project/buildroot/configs/fragments/rk-ota.config       # rk_ota（RK_ENABLE_OTA=y）
project/buildroot/configs/fragments/idb-bootconfig.config # idb_bootconfig（SPI NOR + RV1106）
project/buildroot/configs/fragments/{sysstat,fio,i2c-tools,strace,exfatprogs}.config
                                                        # RK_ENABLE_* 可选工具
```

可选工具 fragment 均已在 uClibc 外部工具链下完成启用态构建验证（`sysstat`/`fio`/
`i2c-tools`/`strace`/`exfatprogs`）；默认固件不启用。

项目自定义工具放在 `project/buildroot/package/`（BR2_EXTERNAL package）：

```text
project/buildroot/package/
├── luckfox-toolkits/          # /usr/bin/io、/usr/bin/rk-reboot
├── luckfox-stressapptest/     # /bin/stressapptest
├── luckfox-rockchip-test/     # /rockchip_test、/etc/init.d/S99_auto_reboot
├── luckfox-rk-ota/            # /usr/bin/rk_ota（依赖 OpenSSL/zlib）
└── luckfox-idb-bootconfig/    # /bin/idb_bootconfig、S80idb_bootconfig
```

加载顺序：`storage.mk` → `system.mk` → `features.mk` → `solution.mk`，随后
`sysdrv/mk/config.mk` 统一计算 `BUILDROOT_FRAGMENT_PATHS`，`buildroot.mk`
在 defconfig 生成 `.config` 后按顺序合并 project fragment 与 solution fragment，
再执行 `olddefconfig`/`source`。新增通用工具时优先在对应 fragment 中选择标准
Buildroot package，而不是继续扩展 `sysdrv/tools/board/boardtools`。

工具链保持 external uClibc，不要改成 glibc/musl 或修改工具链路径表达式，否则预编译
媒体库/应用库的 ABI 不兼容：

```conf
BR2_TOOLCHAIN_EXTERNAL=y
BR2_TOOLCHAIN_EXTERNAL_CUSTOM=y
BR2_TOOLCHAIN_EXTERNAL_PATH="$(BR2_EXTERNAL_LUCKFOX_PATH)/../../tools/linux/toolchain/arm-rockchip830-linux-uclibcgnueabihf"
BR2_TOOLCHAIN_EXTERNAL_CUSTOM_PREFIX="arm-rockchip830-linux-uclibcgnueabihf"
```

修改后重建 rootfs 并重新打包：

```bash
./build.sh rootfs
./build.sh firmware
```

增删软件包或怀疑 target 有残留时，可先清理 rootfs 再构建：

```bash
./build.sh clean rootfs
./build.sh rootfs
./build.sh firmware
```

## 4. 相关定制入口

| 用途 | 位置 |
| --- | --- |
| 板级/存储/rootfs Buildroot fragment | `project/buildroot/configs/fragments/`（`project_add_buildroot_fragment`） |
| 项目 BR2_EXTERNAL package | `project/buildroot/package/`（`external.mk`/`Config.in`） |
| solution Buildroot fragment | `project/solutions/<name>/buildroot/`（`solution_add_buildroot_fragment`） |
| BusyBox 配置 | `project/buildroot/board/luckfox/busybox.config`（中文显示使用标准 `CONFIG_UNICODE_SUPPORT`/`UNICODE_WIDE_WCHARS`，不再打补丁） |
| 公共 rootfs 文件 | `project/buildroot/board/luckfox/rootfs-overlay/` |
| rootfs post-build 脚本 | `project/buildroot/board/luckfox/post-build.sh`（应用 `RK_POST_OVERLAY`，支持公共 overlay 名与 solution 相对路径） |
| 板级 rootfs overlay | `project/rootfs/overlays/overlay-*/` |
| 方案 rootfs overlay | `project/solutions/<name>/rootfs/overlay/` |
| Buildroot 全局 patch | `project/patches/buildroot/<pkg>/<version>/` |
| uClibc/旧工具链兼容 patch 说明 | [板级移植指南](porting-new-board.md) |

overlay、patch 的选择与新增规则见 [配置系统入门](configuration.md)。

## 5. 常见建议

- 工具链保持 uClibc/外部 GCC 8.3 配置；
- 新包先确认能在 GCC 8.3/uClibc 下编译，否则在
  `project/patches/buildroot/<pkg>/<version>/` 加最小兼容 patch；
- 修改 BusyBox 功能改 `project/buildroot/board/luckfox/busybox.config`，不要只改
  解压树里的 `package/busybox/busybox.config`；
- 精简体积与包占用分析见 [Buildroot 体积分析](buildroot-size.md)。

---

**文档导航**：[文档首页](../README.md) · [入门指南](../getting-started/README.md) · [定制开发](README.md) · [深入参考](../reference/README.md) · [专题研究](../topics/README.md) · [工程历史](../history/README.md)
