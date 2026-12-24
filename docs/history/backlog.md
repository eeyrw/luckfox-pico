# SDK 工程整理 Backlog

> **读前提示**：这是工程整理的 Backlog 和历史记录，不是新手教程。第一次使用请看
> [入门指南](../getting-started/README.md)。

> 说明：已完成条目中的旧路径/旧变量名按当时阶段保留作为历史记录；当前结构以
> [project/ 目录说明](../reference/project-layout.md)、[构建流程详解](../reference/build-flow.md) 和 [配置系统入门](../customization/configuration.md) 为准。

状态说明：`[ ]` 未开始，`[~]` 进行中，`[x]` 已完成。

## P0：高收益、低风险

- [x] **P0.1 拆分 `project/build.sh`**
  - 将参数分发、公共工具、板级选择、Buildroot/内核配置、rootfs 组装、镜像打包拆成独立模块
  - 去掉 `eval "${option}"` 动态分发
  - 修正错误分支里的 `exit 0`，确保失败返回非 0
- [x] **P0.2 隔离 legacy rootfs 路径**
  - 原 Buildroot、busybox、custom 三套 rootfs 路径不要继续混在主流程里
  - legacy 逻辑集中到明确目录/开关，默认 Pico Max Buildroot 流程不依赖
- [x] **P0.3 收敛 rootfs 组装逻辑**
  - 统一 `__PACKAGE_ROOTFS` / `__PACKAGE_OEM` / `__PACKAGE_USERDATA` / overlay / coredump / post clean
  - 已将组装逻辑拆入 `project/scripts/lib/rootfs.sh` 和 `package.sh`
  - legacy `rootfs_script.tar` 中不与 Buildroot 冲突的文件已迁入 `external/board/luckfox/rootfs-overlay`
  - Buildroot 模式不再重复解压 legacy rootfs/toolchain runtime 文件；busybox 模式保留旧逻辑，custom 路径已在 P2 评估中移除
- [x] **P0.4 精简 BoardConfig**
  - 抽出 `project/cfg/BoardConfig_IPC/board-common.sh`（芯片/架构/工具链/misc）
  - 抽出 `project/cfg/BoardConfig_IPC/board-buildroot-common.sh`（Buildroot 公共默认项）
  - 每个 BoardConfig 只保留板级差异和必要注释；`LF_ORIGIN_BOARD_CONFIG` 不再手写，由 `build.sh` 统一生成 `RK_BOARD_CONFIG_NAME`
- [x] **P0.5 统一分区解析**
  - 新增 `sysdrv/tools/pc/toolkits/partition_common.sh` 作为唯一分区解析实现
  - `build.sh` 和 `get_part_info.sh` 都复用该实现
  - `get_part_info.sh` 不再依赖 `bc`，统一输出十六进制偏移
- [x] **P0.6 统一板级配置入口，消除直接 make 的隐式默认配置**
  - `build.sh` 从 BoardConfig 生成统一的 `output/config/board.mk`，包含板级变量、派生路径、分区派生变量和实际并行数；不写入 Wi-Fi 密码
  - `sysdrv`、`media`、`project/app` 的 Makefile 统一通过 `project/mk/board_config.mk` 加载该配置；缺少配置时明确报错，不再静默回退到 evb/emmc 默认值
  - `board.mk` 使用 `?=` + `export`，激活中的 `build.sh` 环境和命令行覆盖优先
  - 新增 `--board <path|filename>` 非交互选择 BoardConfig，不修改 `.BoardConfig.mk` 符号链接；移除 app、drv_ko、rockit、kmpp 对 `.BoardConfig.mk` 的内部 fallback
  - 已实测直接 `make -C sysdrv kernel` 使用当前 Pro Max 配置成功
- [x] **P0.7 构建工具显式路径与依赖**
  - kernel 镜像阶段 `mkimage` 已显式传入 `sysdrv/tools/pc/uboot_tools/mkimage`，不再依赖 PATH 中是否已经复制过工具
  - `project/scripts/mk-fitimage.sh` 优先使用同目录 `mkimage` 或 SDK 内 `uboot_tools/mkimage`，最后才回退到 PATH
  - `mkenvimage`、`mk-tftp_sd_update.sh`、`compress_tool` 等调用均走显式工具路径或 `build_tool` 检查
- [x] **P0.8 只读命令无副作用**
  - `build.sh` 先解析命令，再判断是否需要 `__PREPARE_BOARD_CFG`
  - `info`、`check`、`tool`、`clean`、`save` 等命令不再通过 `__PREPARE_BOARD_CFG` 写 `output/image/.env.txt`、生成 `S20linkmount` 或覆盖 `board.mk`
  - 已验证 `./build.sh info` 前后 `board.mk`、`.env.txt`、`S20linkmount` 的内容和 mtime 均不变化
- [x] **P0.9 构建过程不修改源码树**
  - `build_app` 生成的 Wi-Fi 配置改到 `output/out/wifi/wpa_supplicant.conf`，不再写 `project/app/wifi_app/wpa_supplicant.conf`
  - Buildroot 构建不再调用 `curl` 测速后 `sed -i` 修改 `.config`，镜像源固定由 BR2_EXTERNAL defconfig 决定
  - 完成：fastboot 的 rockit/kmpp 内置驱动改为 solution 所有的
    `solutions/fastboot/kernel/prebuilt/` + `kernel/patches/`（只改 solution 工作树），
    `sync-patched-source.sh` 支持 source overlay；删除 kernel.mk 中创建符号链接/改写
    `drivers/Makefile` 的宏，vendor kernel 构建期间保持不变
- [x] **P0.10 清理硬编码并行数与 jobserver 警告**
  - `sysdrv/Makefile.param` 统一导出实际 `SYSDRV_JOBS`（优先取 `RK_JOBS`）
  - 驱动顶层只传一次 `-j$(SYSDRV_JOBS)`，内层继承 jobserver
  - 删除 app `MAKEFLAGS += -j...` 等重复并行参数，完整构建无 jobserver 重置警告
- [x] **P0.13 UVC 帧率/卡顿与 ISP 链路排查**
  - 实测 640x480 MJPEG 30fps 正常（5s/150 帧），ISP/DPHY/RKAIQ/VPSS/VENC
    日志链路正常
  - 修复 UVC 带宽：`streaming_maxpacket=3072`，移除 YUYV，MJPEG/H264/H265
    限制到 1080p30，补充 H265 frame-based f2，VENC 显式 `fps=30:30`
  - 记录 UVC/RKMPI 反复启停导致 SFC DMA timeout/UBIFS 只读问题（见
    `docs/reference/troubleshooting.md` 第 13 节），避免 `kill -9` 和循环重启
  - 已落地 `rockchip,sfc-no-dma;` + SPI NAND 50MHz，实测 1080p 推流 + 循环
    UBIFS 写入无 SFC/UBIFS 错误
  - UVC 延迟/启停改造：事件循环非阻塞 + wake pipe、STREAMON 立即启动 V4L2、
    DQBUF 后才归还编码 buffer、去掉每帧 2MB memset、H264/H265 VENC
    `buf_cnt=1`；板端编码→USB 实测约 38–50ms，STREAMON→首帧约 35–41ms
  - 修复内核 UVC gadget request 入队跟踪，消除 STREAMOFF 后 64 个 dwc3
    dequeue 报错和控制请求超时；修复 DQEVENT ENOENT 日志/缓存释放/泄漏
  - 注意保留 `camera_control_stop()` 的 ISP deinit/init，否则下次
    `RK_MPI_VI_EnableChn` 会卡约 1s
  - 修复重复启停后 ISP 首帧 IQ 参数丢失（`can not get first iq setting in stream on`）：
    STREAMOFF 内同步停 VI/VENC 后再同步重置 3A/ISP，不再用异步 stop 标志；
    连续 6 次开关后 `GAMMA_OUT/CCM/LSC/BAY3D/AWBGAIN` 均保持 ON，画面不再变暗/变噪
- [x] **P0.12 记录板端固定地址与 UVC/USB 网卡共存**
  - eth0 静态地址固定为 `192.168.10.93/24`，配置在
    `overlay-luckfox-buildroot-init/etc/network/interfaces`，PC 直连侧可用
    `192.168.10.10/24`
  - USB CDC-NCM 地址保持 `172.32.0.93`（默认标准 CDC-NCM，替代过于 Windows 化的 RNDIS；
    旧 RNDIS 仍保留为显式配置选项）
  - `uvc_app_tiny` 通过 `/tmp/.usb_config` 让 `S50usbdevice` 同时启用 UVC + CDC-NCM，
    不再移动 `S50usbdevice`；UVC 只保留单个 `uvc.gs6` function，避免 UDC 端点不足
- [x] **P0.11 修正易混淆命名并保留旧变量兼容**
  - `RK_LIBC_TPYE` -> `RK_LIBC_TYPE`
  - `RK_ROOTFS_FS_TPYE` -> `RK_ROOTFS_FS_TYPE`
  - `LF_ORIGIN_BOARD_CONFIG` -> `RK_BOARD_CONFIG_NAME`（由 BoardConfig 文件名自动生成）
  - `sysdrv/mk/config.mk` 对旧拼写变量保留 fallback 兼容外部旧板级配置

## P1：中期结构整理

- [x] **抽离 `media/cfg/cfg.mk` 中的芯片/package 开关到板级配置默认层，不再让 media 私有配置覆盖 BoardConfig**
  - `media/cfg/cfg.mk` 改为 `?=` 默认开关，并移除硬编码芯片/工具链对 BoardConfig 的覆盖
  - `media/Makefile.param` 在加载默认配置前由 `RK_CHIP` / `RK_TOOLCHAIN_CROSS` 生成 `CONFIG_RK_CHIP` / `CONFIG_RK_MEDIA_CROSS`
  - BoardConfig 可通过 `export CONFIG_xxx=y|n` 覆盖任意媒体开关；`build.sh` 将 `CONFIG_*` 写入 `output/config/board.mk`
- [~] **P1 收敛 `build.sh` 与 `sysdrv/Makefile` 的重复依赖图，明确各组件依赖与 stamp 校验，避免 `firmware` 静默打包旧产物**
  - 已实现 stage stamp：各构建阶段在 `finish_build` 写入当前 `board.mk` 的 MD5 到 `output/out/stamps/<stage>.stamp`
  - `build_firmware` 会检查 `rootfs`/`media`/`app` stamp，缺失或板级配置变化时给出明确 warning
  - 尚未彻底消除 shell/Makefile 两套编排逻辑，仍待统一依赖声明
- [x] 按板级隔离输出目录（如 `output/<board>/...`），避免切换板子残留 `sysdrv/out`、`objs_kernel`、`media/out`、`app/out`
  - 真实输出位于 `output/boards/<board-id>/{out,image,config,buildroot,work}`
  - `output/{out,image,config}` 保留兼容符号链接；旧扁平输出首次构建时迁移到旧 `.BoardConfig.mk` 对应板
  - sysdrv 输出、内核 `O=`、Buildroot 树、media/app 汇总及包级 `PKG_BIN`/`PKG_BUILD` 均跟随板级工作区
  - `--board <config> info` 等只读命令不创建/迁移输出目录
  - 已验证切换两个板级配置分别构建 `env` 互不覆盖，并完成 `./build.sh all`
- [x] 补充 `project/`、`sysdrv/` 和 `project/app/` 用户态示例的结构文档
  - 新增 `docs/reference/project-layout.md`、`docs/reference/sysdrv-layout.md`、`docs/customization/applications.md`
- [x] **将 `rootfs.sh`/`package.sh` 中大量 heredoc 与 `eval` 动态变量拆成模板和明确参数的分区打包脚本**
  - 已移除分区 fs_type 和 `build_ota` 中的 `eval` 动态执行
  - 静态脚本迁移到 `project/scripts/templates/`：coredump、S20linkmount mount_part、OTA/erase_misc、recovery init 等
  - `rootfs.sh` / `build.sh` 只保留必要的动态片段（如分区 linkdev 生成、Wi-Fi 配置内容、S20 头部）
- [x] **抽出 `sysdrv/Makefile.param`、`project/app/Makefile.param`、`media/Makefile.param` 的公共宏到统一 `project/mk/common.mk`**
  - 统一终端颜色变量
  - 统一 `RK_JOBS` 解析（优先环境变量覆盖，默认 CPU 数-1，单核为 1），子工程分别派生 `SYSDRV_JOBS` / `RK_MEDIA_JOBS` / `RK_APP_JOBS`
- [x] **将 `sysdrv/Makefile` 按 uboot/kernel/buildroot/busybox/rootfs/tools 拆成 include 文件**
  - 主 Makefile 仅保留入口和 include 列表
  - 拆分为 `sysdrv/mk/{config,targets,prepare,uboot,kernel,buildroot,tools,drv,rootfs,env,clean}.mk`
  - legacy busybox 仍由 `sysdrv/legacy/rootfs.mk` 按需 include
- [x] 镜像源选择从构建时静默修改 `.config` 改为显式配置（当前由 BR2_EXTERNAL defconfig 中的 `BR2_PRIMARY_SITE` 固定；`buildroot_mirror_select.sh` 保留但构建流程不再自动调用）
- [ ] 预编译库、工具链、源码和资源包边界整理（下载/安装脚本或 Git LFS）
- [x] 整理详细 SDK 编译/打包流程文档（`docs/reference/build-flow.md`），明确各阶段输入文件与输出文件
- [ ] 合并根目录重复文档和更新记录

## P2：长期架构优化

执行原则：按 `P2.1 → P2.2 → P2.3 → P2.4 → P2.5 → P2.6 → P2.7 → P2.8`
顺序推进，每一阶段保持可独立构建、可回退、可提交；前一阶段的验收未通过前不进入
下一阶段的大改。板级硬件差异通过组合复用，不再为每个板×介质×系统复制一整份配置；
板级构建只关注板子本身，特定应用独立构建实验。

### P2.1 板级 DTS/DTSI 与板级 Kconfig fragment 外部化（当前优先）

- [x] **P2.1.1 建立外部板级硬件目录**
  - 新建 `project/boards/<soc>/<board>/` 与 `project/boards/<soc>/common/`
  - 将 kernel 树内 17 个 Luckfox 板级 `.dts`/`.dtsi` 移到对应 board/common 的 `dts/`
  - 将 U-Boot 树内 Luckfox 板级 DTS、defconfig、板级 fragment 移到外部对应目录
  - vendor kernel/U-Boot 树只保留 SoC/EVB 公共 dtsi、源码和原厂基线，不再保留 Luckfox 板级文件
- [x] **P2.1.2 kernel 构建支持外部 DTS 编译**
  - 预处理 include 顺序为：板级 `dts/` → vendor `arch/arm/boot/dts/`
  - 使用 kernel 自己构建出的 `scripts/dtc/dtc` 和 `-@`（`CONFIG_DTC_SYMBOLS=y`）
  - 直接在 `output/boards/<target>/build/kernel/` 生成 `.dtb`，不向 vendor 树复制/软链文件
  - 板级 DTS 仍可通过 `#include "rv1106.dtsi"` 等引用 vendor 公共 dtsi
- [x] **P2.1.3 外置板级/U-Boot/kernel fragment**
  - 将 `rv1106-bt.config`、`rv1106-gt911-module.config`、
    `luckfox_rv1106-wwan-ndis-ppp.config`、`rv1106-smart-door.config`、
    `rv1106-recovery.config`、`rv1106-nand.config` 等按归属分类到
    board/common/profile 目录
  - 外置 U-Boot 板级配置和 `rk-sfc.config`/`rk-emmc.config` 等项目使用的 fragment
  - 构建时在工作区合并生成最终 `.config`，不修改 vendor 树中的 configs
- [x] **P2.1.4 验证 P2.1**
  - 已完成 host 构建验证：15 个组合对应内核/U-Boot 外部 DTS 编译通过，Pro Max（Buildroot/FASTBOOT）kernel 与 U-Boot 构建通过
  - 外部编译得到的 Pro Max DTB 已通过 `mkimage -l` 哈希与构建产物对比（FIT fdt 条目 = 外部 DTS 生成的 dtb）
  - `./build.sh kernel`、直接 `make -C sysdrv kernel` 均可使用外部 DTS
  - 板端验证：通过 `rkflash.sh update` 烧写新整包后正常启动；`androidboot.fwver=uboot-12/22/2026` 确认新 U-Boot 生效，`uname` 为 `5.10.160 #4 Tue Dec 22 12:50:50`；板端 `/proc/device-tree/spi@ffac0000/` 含 `rockchip,sfc-no-dma` 且 `spi-max-frequency=0x02faf080`（50MHz），`/proc/cmdline` 分区表/UBI root 参数与 target 配置一致；USB CDC-NCM、eth0 静态地址、`/oem` 挂载及 UVC 启动/推流（640x480 MJPEG 30fps，2s 60 帧）均通过
  - 已更新 `docs/customization/device-tree.md`、`docs/reference/sysdrv-layout.md`; U-Boot 工作树 `.config` 确认 `CONFIG_ROCKCHIP_SFC_IOMUX=y` 外置 fragment 生效

### P2.2 清理应用特化，板级构建只关注板子

- [x] **P2.2.1 移除板级构建中的应用目标与配置**
  - 删除 `project/app/Makefile` 聚合目标；`build.sh` 移除 `app` 命令、`all` 中的
    `build_app`、`clean app` 及保存 app_out 逻辑
  - BoardConfig 移除 `RK_APP_TYPE`、`RK_AIISP_MODEL`、`RK_AUDIO_MODEL`、
    `RK_NPU_MODEL`、`LF_WIFI_SSID/PSK` 等应用/部署特化项
  - `rootfs.sh`/`package.sh` 不再复制 `app_out` 或按 app 模型筛选内容；firmware 只依赖
    rootfs/media 等板级产物
  - 独立应用仍通过 `project/scripts/debug/app.sh` 或直接 `make -C project/app/<pkg>`
    构建/部署；已验证 `uvc_tiny build` 不受影响
- [x] **P2.2.2 归档/清理不再用于 SBC 的特定应用包与脚本**
  - 评审 `project/app/{rkipc,rk_smart_door,ipcweb,wifi_app,fastboot_client}` 等非 SBC
    应用：移入 archive/独立分支或删除默认可构建入口，只保留按需单独实验的包
  - 清理 `project/cfg/BoardConfig_IPC/luckfox-rv1106-tb-*.sh` 中 `smart_door` 等应用
    启动/杀进程特化逻辑，旧 fastboot 板型确认退役后同步归档
  - 更新 `docs/customization/applications.md`、`docs/reference/build-flow.md`、`docs/reference/project-layout.md`
  - 验收：板级构建流程中不存在特定应用名称/目标/特殊模型变量，默认镜像仅含 SBC 基础系统
  - 完成：旧应用已移到 `project/app/archive/`，`app.sh` 只保留 `uvc_tiny` 快捷入口；BoardConfig 的 smart_door 脚本特化已去除

### P2.3 引入 board / storage / feature / product / target 配置模型

- [x] **P2.3.1 拆分配置层级与目录**
  - `project/boards/<soc>/<board>/board.mk`：硬件事实（DTS、sensor/IQ、板级外设、
    板级 overlay/patch）
  - `project/profiles/storage/*.mk`：启动介质、分区、FS、U-Boot/kernel 存储 fragment
  - `project/profiles/features/*.mk`：wifi/wifibt/rgb/modem/recovery 等能力
  - `project/profiles/product/*.mk`：SBC、UVC、IPC、fastboot 等产品形态
  - `project/targets/*.mk`：只做 `BOARD/STORAGE/ROOTFS/PRODUCT/FEATURES` 组合和少量覆盖
- [x] **P2.3.2 实现统一配置加载器**
  - 固定加载顺序：SoC common → board → storage → feature → product → target → CLI/env
  - 标量覆盖显示来源；列表统一 `+=`；不同硬件层/storage 层重复定义直接报错
  - Wi-Fi SSID/PSK 等部署密钥不写入 target 和生成的 `board.mk`，改为本地 secret/env
  - 生成 `output/boards/<target>/config/{resolved.mk,linux.fragments,uboot.fragments,rootfs.overlays,manifest.txt}`
- [x] **P2.3.3 迁移 15 个 BoardConfig 组合**
  - 基于 9 块板 × `spi_nand`/`spi_nor`/`emmc`/`sd_card` × `buildroot`/busybox/fastboot
    建立 target
  - 旧 `project/cfg/BoardConfig_IPC/BoardConfig-*.mk` 保留名字映射/兼容包装一个周期
  - `./build.sh info`、`--board`、`lunch` 和直接 `make -C sysdrv` 均读取同一份解析结果
  - 只读命令不创建/改写输出文件
- [x] **P2.3.4 验证 P2.3**
  - 对 15 个旧组合比较迁移前后的有效变量、kernel/Buildroot 最终 `.config`、
    DTS、overlay 列表和分区参数
  - `info` 输出显示每个关键参数的来源层，便于排查
  - 完成：15 个组合均通过 `build.sh --board ... config` 验证，生成 `resolved.mk`、`linux.fragments`、`uboot.fragments`、`rootfs.overlays`、`manifest.txt`

### P2.4 统一分区表与镜像定义

- [x] **P2.4.1 用结构化分区表替换两套字符串**
  - 在 storage profile 中维护单一分区表（名称、大小/偏移、FS/类型、镜像来源）
  - 由同一份定义派生 `mtdparts`/`blkdevparts`、env 大小/偏移、rootfs 挂载表/
    `S20linkmount`、各镜像打包参数和 update/factory 清单
  - 移除 `RK_PARTITION_CMD_IN_ENV` 与 `RK_PARTITION_FS_TYPE_CFG` 的同步维护
  - 完成：storage profile/target override 统一使用 `set_partition_table` 单表定义，自动派生旧变量与 `RK_PARTITION_TABLE` manifest；旧变量仅作为过渡兼容输出保留
- [x] **P2.4.2 收敛 boot/FIT 镜像生成**
  - 统一 kernel `mkimg` 与 `project/scripts*/mk-fitimage.sh` 的 FIT/boot.img 生成逻辑
  - 合并 `project/scripts/` 与 `project/sfc_scripts/` 中重复的 FIT/压缩/恢复脚本
  - 完成：`sfc_scripts` 重复目录已删除，fastboot ITS 文件合并到 `project/scripts/`；`mk-fitimage.sh` 统一支持新/旧 DTB 布局与 `preload_none`
  - boot 镜像根据同一份存储/产品配置生成，不再按板型散落分支
- [x] **P2.4.3 验证 P2.4**
  - 对比迁移前后各分区镜像的 offset/size、env 内容、bootargs 和 update.img 结构
  - 至少验证 `spi_nand`、`emmc`、`sd_card` 三种打包路径
  - 已通过 15 个 target 的 config 生成和 Pro Max SPI_NAND firmware 验证；Pro Max SPI_NAND 整包 `update.img` 已通过 Loader 模式实机烧写启动验证
  - SD_CARD RV1103 Pico 完整 host 构建通过：`rootfs.img` 227M ext4、`userdata.img` 9.6M ext4、`sd_update.img` 516M（偏移按 manifest 分区表，rootfs growup 至末尾）、`update.img` 15M；FIT boot、env bootargs（`root=/dev/mmcblk1p6 rootfstype=ext4`）验证通过
  - EMMC RV1106 Ultra 完整 host 构建通过：`boot.img` 3.7M、`oem.img` 46M ext4、`userdata.img` 9.6M ext4、`rootfs.img` 419M ext4（mkfs 6144M 后 resize2fs -M 裁剪）、`update.img` 479M；env bootargs 为 `root=/dev/mmcblk0p7 rootfstype=ext4 rk_dma_heap_cma=66M`，update.img 内 uboot/boot/oem/userdata/rootfs 偏移与 manifest 一致
  - Buildroot/uClibc 兼容修复：`procps-ng`（xlocale）、`pppd`（getauxval/`__GLIBC__` 兼容宏）patch 已加入 `project/patches/buildroot/`；`e2fsprogs` host helper 修复 config/dirpaths 头路径

### P2.5 patch 与第三方源码边界整理

- [x] **P2.5.1 建立统一 patch 仓库**
  - 新建 `project/patches/{linux,uboot,buildroot,packages,media}/<version>/`
  - 约定按编号排序或 `series` 显式排序，统一在工作区应用，禁止修改 vendor 源树
  - 构建 manifest 记录实际生效的 patch 列表
  - 完成：新增 `project/patches/` 结构；android-tools/eudev/kmod/util-linux/openssl/busybox patch 已迁入并更新 Makefile 引用
- [x] **P2.5.2 清理重复/隐藏 patch**
  - 去掉 sysdrv 板级包内“源码树内 patch + `*-patches` 目录”的重复副本
    （android-tools、eudev、openssl 等）
  - 将 busybox/media 的 patch 收敛到统一目录，保留单一应用入口
  - 已完成 sysdrv 板级包、Buildroot external 与 media 第三方包 patch 目录迁移
  - Buildroot external 已迁到 `project/buildroot/`，其
    `BR2_GLOBAL_PATCH_DIR` 指向 `project/patches/buildroot`
- [x] **P2.5.3 提取项目自有 kernel/U-Boot 改动**
  - 以干净 vendor 源码为基线，将 UVC gadget、SFC 相关修改、后续驱动修复等整理成
    `project/patches/linux/<version>/`
  - 清理 kernel/U-Boot 树中不再引用的 Luckfox 文件
  - 验证“vendor 基线 + patch 系列”可重现当前固件行为
  - 完成：UVC gadget 项目改动已提取为 `project/patches/linux/5.10.160/0001-uvc-gadget-track-queued-usb-requests.patch`；vendor kernel 恢复干净基线；U-Boot patch 目录已建立（当前无源码 delta）。新增 `project/scripts/sync-patched-source.sh` 在板级工作树应用 patch 并写 manifest
- [x] **P2.5.4 验证 P2.5**
  - 检查不存在同一 patch 两份副本、不存在直接修改 vendor 源码树的构建步骤
  - 从干净源码重新应用 patch 并完成构建
  - 完成：Pro Max kernel 从干净 vendor 基线 + patch 构建通过（工作树 patch 生效、vendor 树无变化）；U-Boot 从干净 vendor 基线建工作树构建通过；patch 清单记录于 `work/sysdrv/{kernel,uboot}_patches.list`

### P2.6 rootfs / oem / userdata 组装与 staging 统一

- [x] **P2.6.1 重构板级输出目录**
  - 完成：`output/boards/<target>/build/{work,out,buildroot}/` 承载全部中间构建；`stage/{rootfs,oem,userdata,boot}/` 为最终组装/调试安装区；`image/` 只放最终镜像
  - kernel/uboot 不再复制 `out/sysdrv_out`；media 不再复制 `out/media_out`，打包直接从 `build/work/{sysdrv,media}` 读取；board 根 `work/out/buildroot` 保留兼容链接，旧镜像目录迁移时清理
  - 保持 `output/boards/<target>/` 隔离和 `output/{out,image,config}` 兼容链接；Pro Max SPI_NAND 重新构建 kernel/uboot/rootfs/media/firmware 验证通过
- [x] **P2.6.2 Buildroot / overlay / app / media 统一组装**
  - Buildroot `TARGET_DIR`/产物直接进入 `stage/rootfs`，静态 overlay 由 Buildroot
    post-build 一次性应用
  - media/app/ko/IQ 按 product/storage 配置安装到 `stage/oem`，userdata 写到 `stage/userdata`
  - 已去掉 `rootfs.tar` 打包→解包往返：build_rootfs 直接从 sysdrv rootfs 目录复制到板级 rootfs 输出，`__PACKAGE_ROOTFS` 直接校验目录；后续 overlay/staging 合并仍待完成
  - 移除重复的 rootfs 拷贝、heredoc 生成逻辑，统一使用模板
  - 完成：rootfs tar 往返已去除，board rootfs/oem/userdata staging 已统一到 `stage/`，静态 overlay 目录迁到 `project/rootfs/overlays/` 并由统一 post-build 脚本应用
- [x] **P2.6.3 收敛 legacy rootfs/fastboot 分支**
  - buildroot 与 busybox 共用 staging/打包边界；busybox/fastboot 作为明确 product 分支隔离
  - recovery tiny rootfs 复用同一套基础 rootfs 组装接口
  - 完成：新增 `stage_rootfs_tree` 作为 Buildroot/legacy busybox/recovery 共用 staging 接口；`busybox` 目标统一用 `BUSYBOX_ROOTFS_DEST` 支持普通与 tiny rootfs；recovery tiny rootfs 先构建到 `build/work/sysdrv/tiny_rootfs_recovery`，再 stage 到 `stage/recovery_rootfs`；修复 fastboot recovery 仍引用 build/out 旧路径的问题
- [x] **P2.6.4 验证 P2.6**
  - 对比迁移前后 `stage/rootfs`、`stage/oem`、`stage/userdata` 文件清单和内容
  - 推流、启动脚本、IQ/ko/媒体库路径不回归
  - 完成：Pro Max SPI_NAND Buildroot 重打包输出 `stage/rootfs` 89M、`stage/oem` 28M、
    `stage/userdata` 4K，根 `etc/init.d` 启动脚本、IQ/CAC、媒体库和 47 个 ko 布局完整；
    临时打包测试 `update-rootfs.sh --dry-run` 仅见时间戳差异；板端烧写确认 USB CDC-NCM
    `172.32.0.93`、eth0 `192.168.10.93`、`/oem/usr/ko`/`librkaiq.so`/`librockit.so`/
    `librockchip_mpp.so` 路径正常，单 `uvc.gs6` 的 MJPEG/H264/HEVC 640x480@30 推流正常
    （2s/60 帧）。Fastboot busybox rootfs 从 29M 裁剪到 18M erofs 后适配 20M ramdisk，
    `boot.img`/`update.img` 打包通过。

### P2.7 精简编译与打包编排

- [x] **P2.7.1 单一构建编排与真实依赖**
  - `build.sh` 退化为薄入口：解析 target/命令、生成解析配置、调用统一构建入口
  - 消除 `project/scripts/lib/build.sh` 与 `sysdrv/mk/*.mk` 的重复阶段编排
  - 已实现 stage stamp 强校验：firmware 前检查 `uboot kernel rootfs media`，缺少 stamp、配置变化或阶段输入文件内容变化时直接失败
  - 完成：删除 `sysdrv/mk/env.mk` 及旧 `make -C sysdrv env`；`sysdrv/mk/targets.mk` 删除旧
    `all: uboot kernel rootfs env` 编排，默认目标改为 `help`，仅保留 `clean/distclean/info/help`
    和 `uboot|kernel|rootfs|drv|pctools|boardtools` 等单阶段入口；`env.img`、镜像打包与
    `update.img` 统一由 `project/build.sh` + `scripts/lib/*.sh` 负责。
- [x] **P2.7.2 精简阶段与增量构建**
  - 明确 `configure → uboot/kernel/media/app/buildroot → stage → image → firmware`
    的 DAG，允许独立阶段并行
  - `firmware` 只做镜像打包，不再重新决定 app/media/rootfs 内容
  - kernel 已移除每次无条件 `mrproper`/`distclean`，改为在板级 O= 工作区增量构建；`kernel_clean` 仍提供完整清理
  - 已清理过时的 `save uboot/kernel/buildroot` 分支（对应源码树已外置，配置修改统一走 kernelconfig/buildrootconfig），简化 `clean all`，合并 rootfs 准备/staging helper
  - 完成：`build_info` 输出收敛为 SDK/目标/BoardConfig/输出路径/manifest/关键有效变量；
    stage stamp 与输入摘要验证通过；Fastboot 增量只重跑失败阶段（rootfs→media→firmware），
    未重跑已通过的 uboot/kernel；recovery 测试耗时 2m40.9s（临时 target 覆盖后已撤销）
- [x] **P2.7.3 验证 P2.7**
  - 验证无改动二次构建只重跑必要阶段
  - 修改 DTS、kernel fragment、app 或分区表分别触发正确的重编/重打包
  - `firmware` 在缺失或过期依赖时明确失败，不静默打包旧产物
  - 完成：stage stamp 记录配置 MD5 + 阶段输入摘要（DTS/fragment/patch/Buildroot/overlay 等）；firmware 检查 `uboot kernel rootfs media`。已验证：无改动 `firmware` 仅重打包通过；临时修改 DTS 内容不重建 kernel 时 `firmware` 明确报 `'kernel' inputs changed` 失败；移除 `media.stamp` 时明确报缺 stamp 失败；恢复后重新 `firmware` 通过；`kernel` 二次构建仅约 13.6s，未重编整树

### P2.8 清理兼容层、文档与全组合回归

- [x] **P2.8.1 移除迁移兼容层**
  - 删除旧 `project/cfg/BoardConfig_IPC/` 真实配置（保留必要目标映射或彻底切换）
  - 删除重复脚本、未引用的 vendor 树内 Luckfox 文件、旧输出迁移临时代码
  - 确认 `project/buildroot/`、`project/patches/`、`project/boards/` 为唯一事实来源
  - 完成：删除 15 个旧 BoardConfig 包装和旧 `project/cfg` 目录；15 个分散 profile 文件收敛为 `profiles/{storage,system,features}.mk` 三张表；pre/post 钩子脚本迁到 `project/rootfs/scripts/`；删除旧输出布局迁移代码、废弃的 `gen_patches_body.sh` 和 `sysdrv/source/buildroot` 兼容链接；15 个 target 配置回归全部通过，变量与迁移前逐项一致
- [x] **P2.8.2 文档更新**
  - 更新 `docs/reference/build-flow.md`、`docs/reference/project-layout.md`、`docs/reference/sysdrv-layout.md`、
    `docs/customization/device-tree.md`、`docs/history/backlog.md`
  - 记录如何新增一块板、一个 storage 形态、一个 feature/product，以及如何整理 patch
  - 完成：新增 `docs/customization/porting-new-board.md`，覆盖新板/新 SoC、板级 DTS、kernel/U-Boot fragment、storage/feature/product、rootfs overlay/钩子、Buildroot/patch、编译/烧写/bring-up 验收和文件增删改清单；同步索引和配置参考文档
- [x] **P2.8.3 全组合回归**
  - 至少验证：RV1106 Pro Max SPI_NAND Buildroot（SBC/UVC 手动部署）、
    RV1103 SD_CARD/EMMC、RV1106 EMMC、Fastboot/busybox、recovery 路径
  - 汇报构建耗时、镜像布局和已知遗留差异
  - 完成：
    - **RV1106 Pro Max SPI_NAND Buildroot**：uboot/kernel/rootfs/media/firmware 全链路通过；
      `update.img` 78M、`boot.img` 3.6M、`oem.img` 19M、`rootfs.img` 53M、`userdata.img` 1.9M；
      已通过 Loader 模式烧写并验证启动、USB CDC-NCM、eth0、IQ/ko/媒体路径及 UVC
      640x480 MJPEG 30fps 推流。
    - **RV1103 Pico SD_CARD Buildroot**：完整构建通过；`rootfs.img` 227M ext4、
      `userdata.img` 9.6M ext4、`sd_update.img` 516M、`update.img` 15M；
      env bootargs 为 `root=/dev/mmcblk1p6 rootfstype=ext4`。
    - **RV1106 Ultra EMMC Buildroot**：完整构建通过；`boot.img` 3.7M、`oem.img` 46M ext4、
      `rootfs.img` 419M ext4、`userdata.img` 9.6M ext4、`update.img` 479M；
      env bootargs 为 `root=/dev/mmcblk0p7 rootfstype=ext4 rk_dma_heap_cma=66M`。
    - **SPI_NAND Fastboot/busybox + recovery**：uboot/kernel/rootfs/media/firmware 通过；
      `boot.img` 12M、`meta.img` 384K、`userdata.img` 1.9M、`update.img` 16M；
      `boot.img` FIT 内 rootfs erofs 18M、gzip 8.7M，满足 DTS `ramdisk_r` 20M/`ramdisk_c` 16M；
      `media` 阶段约 25s；recovery 临时开启 `RK_ENABLE_RECOVERY=y` 构建耗时 2m40.9s，
      生成 `recovery.img` 2.4M、`stage/recovery_rootfs` 含 `RkLunch.sh`/`RK_OTA_erase_misc.sh`/
      `S99lunch_recovery`，测完已恢复 target 与 `config/board.mk`（MD5 与已有 stamp 一致）。
    - 回归中修复：`sysdrv/mk/config.mk` 外置驱动目录在板级 `KERNEL_DIR` 下改为绝对路径；
      `mk-fitimage.sh` 兼容无 thunder-boot 节点的 legacy fastboot DTB `ramdisk_c/ramdisk_r`；
      新增 `solutions/fastboot/rootfs/scripts/pre-oem.sh` 裁剪 legacy busybox rootfs 的 gdb/adbd/VQE；
      `firmware` 合并前清理旧 `rootfs/oem` 避免残留。
    - 已知遗留：P0.9 fastboot 驱动模块编译仍通过板级 kernel 工作树修改
      `drivers/Makefile`/建立符号链接（与 vendor 源 hardlink 共享 inode，构建后已恢复
      vendor 树）；busybox fastboot 板型仍为 legacy 且不包含应用（应用独立部署），
      是否退役归档待确认。
- [x] **P2.0 评估移除/归档不再维护的 legacy busybox/custom rootfs 构建路径**
  - 结论：`custom` rootfs 无 BoardConfig/资产引用且实现残缺，已移除并改为对未知 rootfs 类型明确报错
  - `busybox` rootfs 仍被两个 FASTBOOT 板级配置依赖，且 recovery tiny rootfs 复用其 `busybox` 目标，暂保留为 legacy 路径
  - 归档前置条件记录在 `docs/reference/sysdrv-layout.md`（FATBOOT 板退役/迁移 Buildroot、recovery 独立 tiny rootfs 方案）
  - 待确认是否废弃 FASTBOOT busybox 板型后再执行真正归档

## P3：构建配置与 shell/Make 接口收敛

当前盘点：核心构建/工具/钩子 shell 约 28 个文件、5,000 余行；核心配置/Make
约 35 个文件、2,000 行；直接配置输入约 31 个 `RK_*/LF_*` 变量，但 shell 与
Makefile 实际读取了 100 余个包含派生路径、模式开关、兼容别名的全局变量。

- [x] **P3.1 拆分自动生成的配置输出**
  - 将 `output/boards/<board-id>/config/board.mk` 拆为：
    - `inputs.mk`：板级/存储/rootfs/feature/solution 等稳定配置输入；
    - `paths.mk`：输出路径、staging 路径、派生分区参数和运行期内部状态；
    - `board.mk`：仅作为兼容聚合入口 include 上述两个文件，保证直接
      `make -C sysdrv/media/app` 不破坏；
    - `resolved.mk`：保留完整展开快照供人工检查/调试。
  - stage stamp 配置指纹改为按阶段散列对应配置变量，不依赖兼容聚合文件或整份 `inputs.mk`/`paths.mk`。
  - 记录各变量归属，避免继续把运行期变量写入用户配置。
  - 完成：16 个 target 配置重新生成验证，`resolved.mk` 变量集与拆分前逐项一致；
    `board.mk` 变为聚合入口，直接 `make -C sysdrv info` 正常。

- [x] **P3.2 solution hook 约定与显式上下文**
  - solution 提供 `hooks/<phase>.sh` 约定（pre-oem、post-build、package 等），自动发现，
    逐步替代 `RK_PRE_BUILD_OEM_SCRIPT` / `RK_POST_BUILD_SCRIPT` / `RK_POST_OVERLAY`；
  - hook 通过明确上下文（stage 目录、output image、board id、boot medium 等）调用，
    不依赖全部内部 `RK_PROJECT_*` 全局变量；
  - 兼容旧的 hook 变量覆盖方式，迁移期不破坏外部 BoardConfig。
  - 完成：三个旧 `__RUN_*` 包装合并为 `run_hook_script`，以 `env -i` 仅传入
    `HOOK_*` 上下文和旧兼容变量；solution 支持 `hooks/<phase>[-<medium>].sh`
    自动发现，`solution_set_hook` 取代两个重复 helper；fastboot 的 emmc/spi_nand
    post-build 合并为一份 `hooks/post-build.sh`，公共/solution 钩子脚本改用
    `HOOK_STAGE_*` 变量；旧 `RK_*_SCRIPT` 覆盖方式保留。

- [x] **P3.3 fastboot 行为从通用脚本迁入 solution hook**
  - 把 `build.sh`/`rootfs.sh`/`package.sh` 中 `RK_ENABLE_FASTBOOT`、
    `LF_ENABLE_SPI_NAND_FAST_BOOT`、recovery/ramdisk 等产品分支逐步迁入
    `solutions/fastboot/hooks/`；
  - 通用流程只保留统一阶段接口，fastboot solution 自行管理 meta、FIT、erofs/romfs、
    MCU overlay、post-build 裁剪等特殊行为。
  - 完成：新增 `hooks/bootargs-extra.sh`（kernel cmdline 追加分区参数）、
    `hooks/mkimg-boot.sh`（erofs/romfs boot FIT 组装）、`hooks/build-recovery.sh`
    （fastboot recovery FIT）；`run_solution_hook` 支持返回 127 走通用回退并支持
    追加 `KEY=VALUE` 上下文。`package.sh` 不再包含 fastboot FIT 模板/路径分支：
    meta 由 `RK_META_SIZE` 触发，rootfs/boot 镜像目标按分区表与 ramdisk 能力选择，
    spi_nand 软链接替换统一遍历镜像；`build.sh` 按 `RK_UBOOT_RKBIN_MCU_CFG` /
    `RK_SOLUTION_KERNEL_OUTPUT_DIR` 走通用能力，recovery 走 hook；`rootfs.sh`
    删除 fastboot 专属 bootargs/ramdisk 条件；删除 `LF_ENABLE_SPI_NAND_FAST_BOOT`。
    剩余 `RK_ENABLE_FASTBOOT` 仅作为 fastboot solution 导出给应用侧的特性标志。
  - 后续解耦：`RK_SOLUTION_SYSDRV_DRIVER_MODULES` 也已删除；fastboot 内置
    rockit/kmpp 驱动改由 solution kernel source overlay + kernel patch 提供，
    kernel 构建不再引用 `sysdrv/drv_ko`。

- [~] **P3.4 收敛 shell 全局变量并拆分大脚本**
  - 消除构建函数运行期修改全局配置（如 recovery 覆盖 kernel fragment、分区推导
    修改 `RK_META_SIZE` 等），改为函数局部参数/返回值；
  - 按职责拆分 `build.sh`、`rootfs.sh`、`package.sh` 与 `common.sh`。
  - 已收敛：recovery 内核构建不再改写全局 `RK_KERNEL_DEFCONFIG_FRAGMENT`；
    删除 7 个 `RK_PROJECT_TOOLS_MKFS_*` 常量变量，直接调用工具脚本；
    staging/ramdisk/OTA/ENV 等纯 shell 内部路径和变量不再 export，`paths.mk`
    从 60+ 项降到约 30 项；`RK_PROJECT_TOOLCHAIN_CROSS`/`RK_PROJECT_TOP_DIR`
    改为直接使用 `RK_TOOLCHAIN_CROSS`/`PROJECT_TOP_DIR`。
  - 已拆分：`rootfs.sh` 的 hook 执行拆到 `hooks.sh`、分区/bootargs 拆到
    `partitions.sh`；`package.sh` 的 `build_mkimg` 拆到 `mkimg.sh`；`rootfs.sh`
    从 640+ 行收敛到约 190 行；模块构建从 rootfs 的隐式依赖拆为独立
    `modules`/`driver` 阶段（`rootfs` 不再触发 kernel/drv 编译）。
  - 阶段实现继续拆到 `scripts/lib/stages/{bootloader,kernel,rootfs,payload,release}.sh`；
    `build.sh` 只保留宿主机工具辅助；删除 `sysdrv/Makefile.param` 中已无引用的
    `MAROC_PKG_RELEASE_ASM*` 宏。

- [~] **P3.5 变量别名收敛与 legacy 清理**
  - 统一 `RK_CHIP`/`CHIP`、`RK_TOOLCHAIN_CROSS`/`SYSDRV_CROSS`、
    `RK_KERNEL_DEFCONFIG`/`KERNEL_CFG` 等别名的生成边界，保留 vendor Make 适配层；
  - 清理确认无用的 `RK_CFG_RAMBOOT`、`RK_CFG_RECOVERY`、`RK_LIBC_TPYE` 等 legacy
    变量和重复路径派生。
  - 已清理：移除 `RK_LIBC_TPYE`/`RK_ROOTFS_FS_TPYE` 拼写兼容分支和 build_all
    中从未设置的 `RK_SPL_DEFCONFIG`/`RK_CFG_RECOVERY`/`RK_CFG_RAMBOOT` 输出；
    仍保留 `RK_*` -> sysdrv Make 别名的兼容生成。

- [x] **P3.6 将 `sysdrv/tools/board` 通用工具迁移到 Buildroot package**
  - 通用工具优先使用 Buildroot 包，不再由 `boardtools` 后置覆盖；Rockchip/Luckfox
    专属工具和脚本迁到 `project/buildroot/package/`（BR2_EXTERNAL）或 rootfs overlay；
    legacy BusyBox/fastboot/recovery 路径单独保留最小 `boardtools`，不再污染 Buildroot rootfs。
  - **P3.6.1** [x] 增加板级/rootfs/storage Buildroot fragment 支持（`RK_BUILDROOT_FRAGMENTS`，
    与 `RK_SOLUTION_BUILDROOT_FRAGMENTS` 合并），纳入 stage 配置指纹和 manifest。
    - 完成：`config_model.sh` 新增 `project_add_buildroot_fragment`，storage 为 NAND/NOR
      追加 `mtd-utils.config`，rootfs profile 追加 `base-tools.config`；`sysdrv/mk/config.mk`
      统一 `BUILDROOT_ALL_FRAGMENTS`，manifest/stage rootfs 指纹包含
      `RK_BUILDROOT_FRAGMENTS`，16 个 target config 均验证通过。
  - **P3.6.2** [x] 第一批通用包迁移：`dosfstools`、`mtd-utils`（含 `flash_eraseall`
    兼容包装脚本）、`eudev`（含自定义 udev rules/usbdevice overlay）；Buildroot
    路径跳过对应 `boardtools` 构建，BusyBox legacy 路径保持原行为。
    - 完成：`base-tools.config` 启用 Buildroot `eudev`（`DYNAMIC_EUDEV`、kmod loading，
      关闭 hwdb/rules-gen）与原 `dosfstools`；`mtd-utils.config` 启用 `MTD` 及 flash/nand/ubi
      工具且不启用 `mkfs.ubifs`/OpenSSL 依赖；`board/luckfox/rootfs-overlay/` 迁入
      `61-usbdevice`/`61-sd-cards-auto-mount` 规则、`usbdevice`、`flash_eraseall` 包装及
      `udev.conf`；`boardtools` 仅 legacy busybox 路径继续构建三者。Pro Max UVC SPI NAND
      `./build.sh rootfs` 通过，stage rootfs 60M，已核对 udev/udevd/udevadm、dosfstools、
      mtd/ubi 工具及动态库依赖完整。
  - **P3.6.3** [x] 第二批通用包迁移：`gdb`/`gdbserver`、`memtester`、`sysstat`、`fio`、
    `strace`、`i2c-tools`、`exfatprogs`；核对 uClibc 构建、路径、体积和开关映射。
    - 已完成默认启用项：`gdb.config`（Buildroot gdb 14.2 + gdbserver + full debugger +
      expat）与 `memtester.config`；Pro Max UVC SPI_NAND `./build.sh rootfs` 通过，stage
      rootfs 65M，`/usr/bin/{gdb,gdbserver,memtester}` 均来自 Buildroot，依赖动态库完整；
      `boardtools` 仅在 legacy BusyBox 继续构建 gdb/memtester。
    - `e2fsprogs` 去重：补齐 `luckfox_pico_w_defconfig` 的 `BR2_PACKAGE_E2FSPROGS=y`，
      Buildroot 路径不再运行 `boardtools/e2fsprogs`（emmc 仅 legacy 保留）。
    - 已为 `RK_ENABLE_SYSSTAT/FIO/I2C_TOOLS/STRACE/EXFATPROGS` 建立可选 fragment 映射
      （`sysstat.config`、`fio.config`、`i2c-tools.config`、`strace.config`、
      `exfatprogs.config`）；当前默认固件均不启用。
    - 已完成启用态 uClibc 构建回归（Pro Max UVC Buildroot 临时启用全部 5 个 fragment）：
      `sysstat` 12.7.5（`/usr/bin/{sar,sadf,mpstat,iostat,pidstat,tapestat,cifsiostat}`、
      `/usr/lib/sa/`）、`fio` 3.38（`/usr/bin/fio`）、`i2c-tools` 4.4
      （`/usr/sbin/i2c*`、`/usr/lib/libi2c.so.0`）、`strace` 6.13（`/usr/bin/strace`）、
      `exfatprogs` 1.2.5（`/usr/sbin/{mkfs,fsck,tune}.exfat` 等）均编译安装成功，
      动态库依赖完整；恢复默认 fragment 后重新 `rootfs`/`firmware` 通过，stage rootfs
      64M，无可选包残留。
  - **P3.6.4** [x] vendor 工具收敛：`android-tools`/adbd、`toolkits`（`io`/`rk-reboot`）、
    `rockchip_test`、`rk_ota`、`idb_bootconfig`。`rndis` 不再迁移：当前方案使用
    CDC-NCM，`boardtools/rndis` 仅作为 legacy 残留清理。
    - 已完成 `android-tools`/adbd：Buildroot `android-tools` 包（同版本 4.2.2）启用
      `BR2_PACKAGE_ANDROID_TOOLS_ADBD=y`，`S50usbdevice` 放入公共 rootfs overlay；
      Buildroot 包已覆盖原 vendor 0001/0002/0003/0005 构建问题，仅保留 3 个行为 patch
      （SIGINT/abstract local socket/login shell）。Pro Max UVC `./build.sh rootfs` 通过，
      `/usr/bin/adbd` 110K 动态链接，动态库依赖完整；`boardtools/android-tools` 仅 legacy
      BusyBox 构建。
    - 已完成剩余 BR2_EXTERNAL package：`luckfox-toolkits`（`/usr/bin/io`、
      `/usr/bin/rk-reboot`，`base-tools.config` 始终启用）、`luckfox-stressapptest` +
      `luckfox-rockchip-test`（`/bin/stressapptest`、`/rockchip_test`、
      `/etc/init.d/S99_auto_reboot`，`rockchip-test.config` 由
      `RK_ENABLE_ROCKCHIP_TEST=y` 启用并同时选择 memtester）、`luckfox-rk-ota`
      （`/usr/bin/rk_ota`，`rk-ota.config` 由 `RK_ENABLE_OTA=y` 启用）、
      `luckfox-idb-bootconfig`（`/bin/idb_bootconfig`、
      `/etc/init.d/S80idb_bootconfig`，`idb-bootconfig.config` 由 SPI NOR + RV1106
      启用）。Pro Max UVC `./build.sh rootfs` 通过，`io`/`rk-reboot`/`stressapptest`
      来自 Buildroot 且动态依赖完整；`rk_ota` 与 `idb_bootconfig` 已做启用态包构建
      （含 OpenSSL 3.5/uClibc 链接）验证，默认固件不启用。Buildroot 路径的
      `boardtools` 已跳过全部对应组件，仅 legacy BusyBox 构建保留旧路径。
  - **P3.6.5** [x] 收敛 busybox legacy/recovery 的 `rootfs_script.tar`/busybox init 依赖，
    删除 Buildroot 路径不再使用的 `boardtools` 组件及重复源码/补丁，更新文档并跑全组合回归。
    - 已完成依赖收敛：Buildroot `ROOTFS_BUILD_ENV` 不再包含 `boardtools`，
      Buildroot 模式 `rootfs_prepare` 仅清理/创建输出目录；删除 `buildroot.mk` 中已死的
      `SYSDRV_BUILD_RAMDISK_FLAG` 分支（Buildroot 不再引用 `rootfs_script.tar`/
      `busybox/init`）。legacy busybox 与 recovery 共用 `legacy_rootfs_base` 目标解压
      `rootfs_script.tar`，legacy `rootfs_prepare` 只额外解压工具链 runtime；
      `busybox` 目标统一安装 busybox 与 `busybox/init`，recovery 仍直接调用 `busybox`
      生成 tiny rootfs。
    - 已精简 `boardtools` 为 legacy 最小集合：`toolkits`（io/rk-reboot）、`gdb`、
      `eudev`、`rndis`、`android-tools`（静态 adbd）、`e2fsprogs`、`dosfstools`、
      `mtd-utils`；删除已迁 Buildroot 或 legacy 不再使用的
      `memtester`/`stressapptest`/`sysstat`/`fio`/`strace`/`i2c-tools`/`exfatprogs`/
      `rk_ota`/`rockchip_test`/`idb_bootconfig` 及旧 `buildroot/busybox`/字体残留，
      并移除 `cfg/package.mk`/`Makefile.param` 中对应 legacy 开关别名。
    - 已去重源码/脚本/补丁：legacy `toolkits` 直接编译
      `project/buildroot/package/luckfox-toolkits/src/`；legacy `android-tools` 复用
      `project/patches/buildroot/android-tools/.../0018-0020` 行为 patch 及 canonical
      `S50usbdevice`/`S99usb0config`；legacy `eudev` 复用 canonical udev rules /
      `usbdevice`；删除重复 patch 与脚本副本。
    - 回归：16 target `config` 通过；Pro Max UVC `rootfs`/`firmware` 通过（Buildroot
      路径不再调用 `boardtools`，`io`/`rk-reboot`/`adbd`/`stressapptest`/gdb 等仍完整）；
      Pro Max SPI_NAND 与 Ultra eMMC 两个 legacy fastboot `rootfs` 通过（adbd 从共享
      patch 重新构建、toolkits 从项目源码编译、eudev rules/usbdevice 与
      `S50usbdevice`/`S99usb0config` 来自 canonical 定义、e2fsprogs/mtd-utils/
      dosfstools 旧路径保留）；recovery tiny rootfs 经 `busybox` 直接生成验证 `init`/
      `rootfs_script.tar` 骨架/`S99usb0config` 正常。

---

**文档导航**：[文档首页](../README.md) · [入门指南](../getting-started/README.md) · [定制开发](../customization/README.md) · [深入参考](../reference/README.md) · [专题研究](../topics/README.md) · [工程历史](README.md)
