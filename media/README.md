# media/：Rockchip 用户态媒体 SDK

`media/` 是 Rockchip 随 SoC SDK 提供的**用户态多媒体库、头文件、示例和算法/标定数据**，
面向 RV1106/RV1103/RV1126/RK3588 等平台。它不包含内核驱动：驱动源码在
`sysdrv/source/kernel` 与 `sysdrv/drv_ko/`，正式方案应用在
`project/solutions/<name>/app/`，归档/调研应用在 `project/app/`。

## 1. 目录结构

```text
media/
├── Makefile                 # 汇总入口：逐个组件构建并汇总到 RK_MEDIA_OUTPUT
├── Makefile.param           # 工具链/CFLAGS/输出路径/安装宏；注入 Buildroot staging
├── cfg/cfg.mk               # 组件默认开关（?=，可被 BoardConfig 的 CONFIG_* 覆盖）
├── rockit/                  # Rockit MPI/TGI 媒体框架（librockit*）
├── mpp/                     # MPP 硬件编解码/处理（librockchip_mpp）
├── rga/                     # RGA2 2D 图形加速（librga）
├── isp/                     # RKAIQ / ISP 3A、IQ 文件、rkisp_demo（librkaiq 等）
├── common_algorithm/        # 音频/视频/音频算法与 Rockit 公共模块
├── avs/                     # AVS 全景拼接库与标定/LUT 数据
├── iva/                     # IVA 智能视觉（librkiva/librknnmrt）
├── ive/                     # IVE 视觉加速（librve/libivs）
├── rkpostisp/               # 后处理 ISP 库与 AIISP 模型
├── security/                # 安全/加解密相关用户态库（默认不构建，按需开启）
├── luckfox/                 # Luckfox sysfs/ADC/GPIO/PWM/SPI/I2C 等板级小工具
├── sysutils/                # Rockchip 系统/GPIO/ADC/PWM 等工具库
└── samples/                 # simple_test 与 example 示例程序
```

各组件大多保留 Rockchip 的 `release_<pkg>_<chip>_<toolchain>/` 预编译基线，也会在存在
源码目录时按组件 Makefile 从源码重建；不要直接修改这些 release 快照。

## 2. 依赖边界：通用库统一由 Buildroot 提供

`media/` 只维护 Rockchip 媒体相关的库、头文件、工具、IQ/CAC、算法数据与样例。
`alsa-lib`、`libdrm`、`libv4l`、`openssl` 等**通用 Linux 用户态库不在 `media/` 内重复
存放或编译**，统一由 Buildroot 2025.02.21 的 package 构建并安装到 rootfs：

- Buildroot 源/构建树：`output/boards/<board-id>/build/buildroot/buildroot-2025.02.21/`
- staging sysroot：`.../output/staging/`（`usr/include`、`usr/lib`、`.../pkgconfig`）
- `media/Makefile.param` 自动发现该 staging 目录，把
  `-I.../usr/include -L.../usr/lib -Wl,-rpath-link,.../usr/lib` 加入 `RK_MEDIA_OPTS`。
- media 组件需要通用库时，直接使用 staging 中的头文件与库；不要再把预编译 tarball
  放回 `media/`，也不要再向 `/oem/usr/lib` 安装同名通用库。
- 部分 vendor 子包/样例内部仍带有自用的第三方代码或头文件副本（例如
  `security/librkcrypto/third_party/libdrm`、`isp/*/rkisp_demo/demo/include/libdrm`、
  `rga/*/rga_samples` 的样例依赖），它们随 vendor 包保留，不承担系统级通用库供给，
  也不会单独安装到 OEM；不要把这类副本当作可复用的通用库。

历史上顶层的 `media/alsa-lib/`、`media/libdrm/`、`media/libv4l/` 已删除。Buildroot
defconfig 中按 target 选择需要的通用库：

- `luckfox_pico_defconfig`：`BR2_PACKAGE_LIBDRM`、`BR2_PACKAGE_LIBV4L`、
  `BR2_PACKAGE_LIBV4L_UTILS`，以及完整 ALSA 工具集（`BR2_PACKAGE_ALSA_UTILS` 全部
  `ALSA_UTILS_*` 子项）
- `luckfox_pico_w_defconfig`：同样启用完整 ALSA 工具集，并额外包含 BlueZ ALSA/
  PulseAudio 等音频组件
- `luckfox_pico_slim_defconfig`：精简集合（仅保留少量基础库）

## 3. 配置与开关

- 默认开关都在 `media/cfg/cfg.mk`，使用 `?=`，例如：
  - `CONFIG_RK_MPP`、`CONFIG_RK_MPP_ALLOCATOR_DRM`、`CONFIG_RK_MPP_TESTS`
  - `CONFIG_RK_RKAIQ`、`CONFIG_RK_ISP_HW_VERSION_V32`、`CONFIG_RK_ISP_BUILD_DEMO`
  - `CONFIG_RK_RGA2`、`CONFIG_RK_RGA2_USE_LIBDRM`
  - `CONFIG_RK_COMMON_ALGORITHM`、`CONFIG_RK_ROCKIT`、`CONFIG_RK_IVA`、`CONFIG_RK_IVE`
  - `CONFIG_RK_CRYPTO`、`CONFIG_RK_AVS`、`CONFIG_RK_ROCKAUTO`
- BoardConfig / solution 可在加载后通过 `export CONFIG_xxx=y|n` 覆盖；`build.sh` 会把
  最终值写入 `output/boards/<board-id>/config/inputs.mk`（兼容聚合入口 `board.mk`）。
- `CONFIG_RK_RGA2_USE_LIBDRM=y` 时 RGA 使用 Buildroot staging 中的标准 libdrm；
  若对应板未构建 Buildroot 会直接报错，而不是回退到 media 私有副本。
- `CONFIG_RK_MPP_ALLOCATOR_DRM=y` 同样依赖 Buildroot staging 中的 libdrm 头文件/库。

## 4. 构建与输出

```bash
# 推荐：走统一入口（自动加载当前板 board.mk / 板级隔离输出，并共享 GNU Make jobserver）
./build.sh media
# 或直接调用（独立 make 时按 RK_JOBS 兜底并行数；也可显式 -j）
make -C media
```

正常顺序是先完成 rootfs（会构建并安装 Buildroot package），再构建 media；
legacy Busybox/FASTBOOT 没有 Buildroot staging 时仍可构建 Rockchip 媒体库，但示例会
被跳过（示例链接的标准 libdrm 由 Buildroot staging 提供，且 legacy 固件不携带这些示例）。
顶层 `media/Makefile` 在 GNU Make jobserver 下并行构建独立组件（依赖关系：
`rockit -> mpp/rga/common_algorithm`、`isp -> rga`、`ive -> rockit`、
`luckfox -> rockit/isp`），组件内部 cmake 构建用 `$(MAKE)` 继承 token，不再各自传 `-jN`。

- 中间构建目录：`output/boards/<board-id>/build/work/media_pkg/<pkg>/`、
  `media_build/<pkg>/`
- 汇总输出：`output/boards/<board-id>/build/work/media/`（`RK_MEDIA_OUTPUT`）
  - `bin/`、`lib/`、`include/`、`share/`、`root/`、`usr/`
  - `isp_iqfiles/`、`avs_calib/`、`avs_lut/`、`rga_samples/`、`rkisp_demo/`、
    `install_to_userdata/`
- 打包时由 `project/scripts/lib/rootfs.sh` 复制到 `stage/oem/`，最终生成 OEM 分区；
  默认固件不包含应用、不注册开机自启应用。IQ/CAC 与 AVS 数据的最终打包选择由
  solution 显式声明（例如 UVC 设置 `RK_CAMERA_SENSOR_IQFILES`/`CAC`，audio_rt 清空），
  rootfs 打包脚本按这些字段复制。

## 5. 常用入口

```bash
./build.sh media                 # 构建 media
./build.sh clean media           # 清理 media
make -C media info               # 打印当前 RK_MEDIA_* / CONFIG_RK_* 配置
```

- 媒体/ISP/MPP 调研与调试：[docs/topics/camera-isp-mpp.md](../docs/topics/camera-isp-mpp.md)
- 音频栈、波束形成（BF）/AI 降噪（AINR）与 ALSA：[docs/topics/audio.md](../docs/topics/audio.md)
- IVE/RVE：[docs/topics/ive-rve.md](../docs/topics/ive-rve.md)
- 编译流程、输出目录与 stage stamp：[构建流程详解](../docs/reference/build-flow.md)
- Buildroot 配置：[docs/customization/buildroot-config.md](../docs/customization/buildroot-config.md)
