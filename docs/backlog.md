# SDK 工程整理 Backlog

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
- [~] **P0.9 构建过程不修改源码树**
  - `build_app` 生成的 Wi-Fi 配置改到 `output/out/wifi/wpa_supplicant.conf`，不再写 `project/app/wifi_app/wpa_supplicant.conf`
  - Buildroot 构建不再调用 `curl` 测速后 `sed -i` 修改 `.config`，镜像源固定由 BR2_EXTERNAL defconfig 决定
  - 剩余：fastboot 驱动仍会修改 kernel `drivers/` 符号链接和 `drivers/Makefile`，需要改为 out-of-tree 或 staging 方式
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
    `docs/pitfalls.md` 第 13 节），避免 `kill -9` 和循环重启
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
  - 新增 `docs/project-layout.md`、`docs/sysdrv-layout.md`、`docs/applications.md`
- [x] **将 `rootfs.sh`/`package.sh` 中大量 heredoc 与 `eval` 动态变量拆成模板和明确参数的分区打包脚本**
  - 已移除分区 fs_type 和 `build_ota` 中的 `eval` 动态执行
  - 静态脚本迁移到 `project/scripts/templates/`：coredump、S20linkmount mount_part、OTA/erase_misc、recovery init 等
  - `rootfs.sh` / `build.sh` 只保留必要的动态片段（如分区 linkdev 生成、Wi-Fi 配置内容、S20 头部）
- [x] **抽出 `sysdrv/Makefile.param`、`project/app/Makefile.param`、`media/Makefile.param` 的公共宏到统一 `project/mk/common.mk`**
  - 统一终端颜色变量
  - 统一 `RK_JOBS` 解析（优先 build.sh 导出值，否则按 CPU 数并兜底 6），子工程分别派生 `SYSDRV_JOBS` / `RK_MEDIA_JOBS` / `RK_APP_JOBS`
- [x] **将 `sysdrv/Makefile` 按 uboot/kernel/buildroot/busybox/rootfs/tools 拆成 include 文件**
  - 主 Makefile 仅保留入口和 include 列表
  - 拆分为 `sysdrv/mk/{config,targets,prepare,uboot,kernel,buildroot,tools,drv,rootfs,env,clean}.mk`
  - legacy busybox 仍由 `sysdrv/legacy/rootfs.mk` 按需 include
- [x] 镜像源选择从构建时静默修改 `.config` 改为显式配置（当前由 BR2_EXTERNAL defconfig 中的 `BR2_PRIMARY_SITE` 固定；`buildroot_mirror_select.sh` 保留但构建流程不再自动调用）
- [ ] 预编译库、工具链、源码和资源包边界整理（下载/安装脚本或 Git LFS）
- [x] 整理详细 SDK 编译/打包流程文档（`docs/build-flow.md`），明确各阶段输入文件与输出文件
- [ ] 合并根目录重复文档和更新记录

## P2：长期架构优化

- [ ] app/media 构建和 rootfs/oem 组装接入 Buildroot package 或 post-image 流程
- [ ] 板级 DTS/DTSI 从 vendor kernel 树中分离维护，降低内核升级冲突
- [x] 评估移除/归档不再维护的 legacy busybox/custom rootfs 构建路径
  - 结论：`custom` rootfs 无 BoardConfig/资产引用且实现残缺，已移除并改为对未知 rootfs 类型明确报错
  - `busybox` rootfs 仍被两个 FASTBOOT 板级配置依赖，且 recovery tiny rootfs 复用其 `busybox` 目标，暂保留为 legacy 路径
  - 归档前置条件记录在 `docs/sysdrv-layout.md`（FATBOOT 板退役/迁移 Buildroot、recovery 独立 tiny rootfs 方案）
  - 待确认是否废弃 FASTBOOT busybox 板型后再执行真正归档
