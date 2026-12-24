# 编译系统审计与修复记录

> **读前提示**：这是构建系统的审计/重构历史记录，不是新手教程。第一次使用请看
> [入门指南](../getting-started/README.md)。当前有效行为以
> [构建流程详解](../reference/build-flow.md) 和 [配置系统入门](../customization/configuration.md) 为准。

本文记录对 Luckfox Pico SDK 构建系统的整体审计：范围、已确认并修复的问题、
系统性问题对应的重构、验证方法，以及当前仍然存在但暂不处理的设计限制。

适用基线：RV1106 / RV1103，SPI NAND / SPI NOR / eMMC / SD，Buildroot 与
legacy BusyBox，外部 `arm-rockchip830-linux-uclibcgnueabihf` 工具链。

相关文档：

- [构建流程详解](../reference/build-flow.md)：阶段输入、输出和目录结构
- [编译与烧写](../getting-started/build-and-flash.md)：日常增量构建与烧写
- [配置系统入门](../customization/configuration.md)：配置分层与生成文件
- [project/ 目录说明](../reference/project-layout.md) / [sysdrv/ 目录说明](../reference/sysdrv-layout.md)
- [常见问题与排错](../reference/troubleshooting.md)：踩坑记录

## 1. 审计范围与方法

覆盖范围：

- 顶层入口：`project/build.sh`、`project/rkflash.sh`
- 配置模型与公共库：`project/scripts/lib/{common,board,config_model,partitions,rootfs,mkimg,package,hooks,build}.sh`、`scripts/lib/stages/*.sh`
- 宿主机脚本：`project/scripts/{mk-fitimage.sh,mk-tftp_sd_update.sh,build-dtb.sh,sync-patched-source.sh,merge-buildroot-fragments.sh}`、`sysdrv/tools/pc/**/mkfs_*.sh`、`sysdrv/tools/pc/**/Makefile`
- `sysdrv` 构建编排：`sysdrv/Makefile.param`、`sysdrv/mk/*.mk`、`sysdrv/legacy/rootfs.mk`
- `media` 编排：`media/Makefile`、`media/Makefile.param`、`media/samples/Makefile`
- 打包/烧写/调试辅助：`project/scripts/debug/*.sh`、`project/scripts/debug/app.sh`

方法：

1. 静态通读脚本与 Makefile，检查参数校验、错误码、引用、全局状态（`IFS`、
   临时变量、`cd`）、静默失败和阶段的输入/输出依赖。
2. 用 16 个 `BoardConfig-*.mk` 做配置解析回归，检查只读命令副作用。
3. 用脚本级夹具验证参数错误、输出格式、FIT 模板替换、TFTP/SD 命令生成。
4. 对当前 UVC 目标重建 `uboot/kernel/modules/rootfs/media/firmware` 阶段，
   验证 stage stamp、工具同步、`.env.txt`、分区镜像和最终 `update.img`。
5. 使用 `bash -n`、`git diff --check` 做语法/格式检查。

## 2. 已修复问题汇总

### 2.1 配置与顶层入口

| 问题 | 影响 | 修复 |
| --- | --- | --- |
| `unset_board_config` 清空所有 `LF_*`，包括 `LF_WIFI_SSID`/`LF_WIFI_PSK` | 与“Wi-Fi 凭据通过本地环境变量提供、不写入配置”的约定矛盾；后续需要凭据的流程拿不到值 | 清理时保留这两项；`write_board_config_mk` 仍绝不持久化它们 |
| `./build.sh tool` 被列入“跳过生成 board.mk”的名单 | 新克隆/未生成配置时 `make pctools` 使用 `sysdrv/out` 默认路径，产物落错位置，后续仍找不到工具 | 让 `tool` 正常执行 `prepare_board_output_layout` / `__PREPARE_BOARD_CFG` / 写配置 |
| `./build.sh check` 依赖检查执行两遍 | 构建日志重复且误导 | 只在非 `check` 命令时执行前置依赖扫描；`check` 命令自身执行一次 |
| `__SHOW_ACTIVE_CONFIG` 内核路径硬编码 `arch/arm` | `ARCH=arm64` 显示错误路径 | 按 `RK_ARCH` 拼接 |
| `rkflash.sh` 默认 `all` 分支不存在、未知参数静默成功、无 `set -e`、路径未引用 | 默认命令不烧写；失败可能返回 0；参数/镜像错误不明确 | 改为 `case` 分发，补 `set -euo pipefail`、镜像存在检查、未知类型/失败返回非 0；`all` 与 `update` 均走 `uf update.img` |

### 2.2 公共库、stage stamp 与 hook

| 问题 | 影响 | 修复 |
| --- | --- | --- |
| `stage_dependency_fingerprint` 缺少 `driver` 依赖（返回 `none`）、缺少 rootfs 的 legacy busybox 输入、缺少部分构建脚本 | 修改 `drv_ko`/内核 patch 或 legacy 输入后 `firmware` 不会发现旧产物 | 统一用路径数组维护依赖：`driver` 覆盖内核配置/patch、solution kernel、solution modules、`drv_ko`；`uboot/kernel` 纳入 `build-dtb.sh`/`sync-patched-source.sh`；`rootfs` 纳入 fragment 合并脚本，busybox 时纳入 boardtools 与 legacy rootfs |
| `build_firmware` 只检查 `uboot/kernel/rootfs/media` | 未检查 `driver`，可能把旧模块/缺失模块打进 OEM；启用 recovery 时不检查 recovery 产物 | 必需 stage 增加 `driver`；`RK_ENABLE_RECOVERY=y` 时额外检查 `recovery` |
| `clean <stage>` 不删除对应 stamp | `clean media`/`clean driver` 后 `firmware` 仍通过 stamp 校验，可能用缺失/旧产物打包 | 新增 `remove_stage_stamps`，clean 各阶段时同步失效相关 stamp（`clean kernel` 同时失效 `kernel`/`driver`） |
| `build_firmware` 旧分支只对 `RK_ENABLE_RECOVERY/RK_ENABLE_OTA` 的非空判断不严谨 | 显式设置为 `n` 时 `build_ota` 仍可能执行 | 统一按 `= y` 显式判断 |
| hook 环境手工白名单容易与新增配置漂移 | 新 `RK_*`/`LF_*` 变量不会自动传给 solution hook | hook 启动环境继承已导出的 `RK_*`/`LF_*`，再叠加固定 `HOOK_*` 上下文和调用参数；显式配置了缺失的 hook 文件直接报错 |
| `finish_build` 中 `cd $PROJECT_TOP_DIR` 未引用 | 路径含空格时失败 | 改为 `cd "$PROJECT_TOP_DIR"` |

### 2.3 分区、rootfs 组装与打包

| 问题 | 影响 | 修复 |
| --- | --- | --- |
| `get_partition_size` / `is_growup_partition` 修改全局 `IFS` 为空 | 调用后同进程后续分词异常（growup 分区场景尤其隐蔽） | 改为函数内 `local IFS=,`，不再破坏调用者 `IFS` |
| A/B 分区判断只处理 `_a` 后缀（`${part_name%_[a]}`） | `rootfs_b`/`system_b` 不识别 | 统一为 `${part_name%_[ab]}` |
| 分区名查找依赖 `grep -w` 子串匹配 | 存在相似分区名时误匹配 | 改用 `partition_name_exists` 精确/去 A/B 后缀比较 |
| `__PACKAGE_RESOURCES` 中多次修改全局 `IFS` 且恢复为空 | 后续函数分词异常 | 用 `read -ra` + 局部数组，移除全局 IFS 修改 |
| `__COPY_FILES` 用 `cp $1/*` | 空目录/仅隐藏文件目录漏拷贝或失败 | 改为 `cp -a "$1"/. "$2"/` |
| `__RELEASE_FILESYSTEM_FILES` 使用 `find | xargs rm` | 文件名空格/空结果不健壮 | 改为 `find -exec rm -rf {} +` |
| userdata staging 每次只叠加拷贝 | 删除 `media/install_to_userdata` 文件后旧文件仍残留进镜像 | 每次打包前清空并重建 `stage/userdata` |
| SPI NAND 镜像替换只判断 `-e` 并 `rm target; mv target` | 上次留下的真实文件会被当作 symlink 处理导致失败 | 只替换 symlink（`-L`），用临时文件安全物化，再清理剩余 `*.ubi` |
| `sd_card` 打包依赖全局 `PACK_TOOL_PATH` 恰好由 `build_updateimg` 设置 | 某些配置下变量未定义 | 在 `build_firmware` 内显式定义打包工具路径 |
| `PACK_TOOL_PATH` 的 unpack 未校验 `update.img` 存在 | 错误信息不直观 | 补齐输入检查与引用 |

### 2.4 宿主机工具与镜像脚本

| 问题 | 影响 | 修复 |
| --- | --- | --- |
| 板级 `pc/` 只检查脚本是否存在，不比较源脚本内容 | 修改 `mk-fitimage.sh`/`mk-tftp_sd_update.sh`/`mkfs_*.sh` 后实际仍执行旧副本 | 新增 `PC_MANAGED_SCRIPTS` + `sync_pc_scripts`/`ensure_pc_tools`；`build_tool` 和各调用点在缺失时构建，已存在时校验内容并同步 |
| `mk-fitimage.sh` 对缩进的 FIT 节点用 `grep '^fdt'`/`^kernel`/`^ramdisk`/`^resource`/`^preload` 匹配 | 实际 ITS 模板节点带空格或 tab，路径替换/preload 跳过逻辑不生效，依赖旧工作树文件或失败 | 改用 `^[[:space:]]*<node>[[:space:]]*\{` 与 `preload` 正则；补参数数量、文件存在检查、debug 输出移除 |
| `mk-fitimage.sh` 的 arm64 `sed -i` 缺少目标文件参数 | `arm64` 目标下 `sed` 无输入文件报错 | 补上 `"$target_its_file"`；同时参数与命令全面引用 |
| `mk-fitimage.sh` 参数检查用 `-o` 连接 | 任意一个文件存在即可通过，缺失文件延迟到 mkimage 才报错 | 分别校验必填文件/目标路径/架构，允许 `NONE`/空 ramdisk |
| `mk-tftp_sd_update.sh` 缺少 `set -e`，依赖 `bc`，函数读写全局 `fileSize`/`partitionSize`/`partitionOffset` | 中途失败可能留下半成品；无 `bc` 环境失败；变量状态共享受输入顺序影响 | 重构为局部变量（`local`），用 Bash 算术/`printf '0x%X'` 替代 `bc`，补参数校验/引用/失败返回；生成内容与原脚本逐字节一致 |
| `mkfs_*.sh` 参数错误时 `exit 0`、`mkfs_erofs.sh` 忽略压缩参数并使用 `eval`、`mkfs_initramfs.sh` 缺 cpio 仍继续 | 非法调用被误判成功、EROFS 压缩配置无效 | 参数错误改 `exit 1`；EROFS 直接传 `-z$erofs_compression_args`；补 cpio 检查与路径引用 |
| `sysdrv/tools/pc/erofs-utils/Makefile` 硬编码 `make -j9` | 与顶层并行度/jobserver 脱节 | 改为受 `RK_JOBS` 控制 |
| `update_dtb_bootargs.sh` / `repack_bootimg.sh` 使用 `exit -1`/错误路径 `return` | 失败返回码不明确/脚本提前退出异常 | 改为 `exit 1`，补明确错误返回 |

### 2.5 构建阶段与 Makefile

| 问题 | 影响 | 修复 |
| --- | --- | --- |
| `sysdrv/mk/uboot.mk` 期望 `make -C u-boot scripts/kconfig/conf` 可用 | 该 U-Boot 2017.09 顶层没有此目标；执行 `clean uboot` 后 `scripts/kconfig/conf` 被清掉，后续 `uboot` 直接失败 | 仅在缺少 `scripts/kconfig/conf` 时用宿主可用的 `sandbox_defconfig` 目标 bootstrap conf 工具，再按原流程加载外部 defconfig/fragment |
| `sysdrv/mk/kernel.mk` 的 `kernel_menuconfig`/`kernel_savedefconfig` 硬编码 `arch/arm/configs` | `ARCH=arm64` 下找不到/写错 defconfig | 改为 `arch/$(ARCH)/configs` |
| `kernel_clean` 删除 `$(SYSDRV_KERNEL_OBJS_BASE)/objs_*` | `clean recovery` 会误删正常内核对象；`clean kernel` 范围过宽 | 只删除当前 `SYSDRV_KERNEL_OBJS_OUTPUT_DIR`；recovery clean 不再删除正常模块目录 |
| `kernel_clean` 在受损工作树上执行 `distclean` 失败后直接退出 | `./build.sh clean kernel` 无法完成，旧 stamp 残留，后续构建也可能继续受损坏工作树影响 | 容忍 `distclean` 失败并始终删除 `objs_kernel`/模块输出/`kernel_src` 工作树（recovery clean 不删共享工作树）；`clean` 在删除产物前先移除对应 stamp |
| `sysdrv/mk/buildroot.mk` 的 `buildroot_clean` 未纳入 `clean` | `clean sysdrv/distclean` 残留 Buildroot 解压/构建树 | 纳入 `clean` 目标并引用路径 |
| `sysdrv/mk/config.mk` 对多值列表误用 `findstring`（`findstring ext4 ext2 ...,$(...)` 永远不会匹配多 token 字符串） | rootfs 分区大小时校验实际是死代码；`UBOOT_NAND_PAGE_SIZE` 通过 shell 变量间接展开，容易受环境影响 | 改用 `filter`；允许 growup 分区 `FAIL` 但分区不存在（`PART_NUM=FAIL`）时报错；NAND 参数改为显式 shell 算术展开 |
| `sysdrv/mk/drv.mk` 直接 `find $(KERNEL_DIR_DRV_KO)/lib/modules/*/kernel` | 无模块/目录不存在时 make 失败或报错 | 先判断 `lib/modules` 目录存在再 find/copy，使用 `-exec ... +` |
| `project/scripts/lib/stages/bootloader.sh` 每次追加 `.env.txt` | 同一进程/重复调用可能累积重复的 `sys_bootargs`/`sd_parts` | 改为确定性重写 `.env.txt`（第二轮进一步去掉硬编码 `sd_parts`） |
| `project/scripts/lib/mkimg.sh` 提示 `"ot found"`、未知架构仅打印不退出、命令/参数未引用 | 错误信息/异常分支不可靠 | 修正文案，未知架构 `exit 1`，补参数/路径引用与 arithmetic 判断 |
| `project/scripts/build-dtb.sh` 未显式创建输出目录 | 自定义输出路径时 dtc 可能写失败 | 生成 dtb 前 `mkdir -p "$(dirname "$dtb")"` |
| `project/scripts/merge-buildroot-fragments.sh` 对空白 fragment 的 `grep -v` 返回 1（`set -e` 下失败） | 空 fragment 会使 rootfs 构建失败 | 追加行改为 `grep ... || true` |
| `project/scripts/sync-patched-source.sh` 空 overlay 数组在严格模式下的边界行为 | 极简环境/旧 Bash 下可能触发 unbound/参数展开问题 | 显式初始化空数组并仅在非空时 `read -ra` |
| `media/samples/Makefile` 先设 `rk_static=1` 又被 `RK_MEDIA_SAMPLE_STATIC_LINK` 的 `else` 覆盖为 `n` | 旧参数 `rk_static=1` 失效 | 改为先默认 `n`，两个启用条件独立叠加 |

### 2.6 本次审计中额外发现的运行时注意项

- `make -n clean` 会打印并**实际执行**包含 `$(MAKE)` 的递归清理行（GNU Make 的已知
  行为），因此不要用 `make -n -C sysdrv clean` 做无副作用的干跑；需要检查变量可以用
  `make -C sysdrv printvars` 或 `./build.sh info`。已记入
  [常见问题与排错](../reference/troubleshooting.md)。
- `clean all` 会删除根目录 `.BoardConfig.mk`、`output/` 和 `config/`，这是破坏性操作；
  日常只清理某一阶段时使用 `./build.sh clean <stage>`（会同时失效对应 stage stamp）。

## 3. 系统性问题与重构说明

### 3.1 构建工具同步：单一来源

旧设计在多个位置调用 `build_tool` 并只判断目标文件“是否存在”。这导致：

- 修改 `project/scripts/mk-fitimage.sh` 后，已有板级 `pc/` 目录不会更新；
- 修改 `sysdrv/tools/pc/*/mkfs_*.sh` 后，`firmware` 直接调用旧副本；
- 新入口或恢复流程容易漏掉某一类工具检查。

现在 `project/scripts/lib/build.sh` 以 `PC_MANAGED_SCRIPTS` 为单一清单，
`PC_REQUIRED_TOOLS` 由各源文件名自动派生；`sync_pc_scripts` 用 `cmp -s` 判断内容变化并同步，
`ensure_pc_tools` 负责“缺失则 `build_tool`，存在则同步脚本内容”。`mkimg`、
`bootloader`、`kernel recovery`、`package` 都改为调用 `ensure_pc_tools`。

### 3.2 Stage 依赖与配置指纹

旧实现把各 stage 依赖散落在多个 `hash_stage_paths` 调用里，且 `driver` 没有依赖，
`clean` 不失效 stamp。现在：

- `stage_dependency_fingerprint` 使用统一的 `kernel_config_paths` 等数组组合各阶段路径；
- `driver` stage 纳入 `drv_ko`、内核配置/patch、solution kernel/modules；
- `rootfs` 针对 `LF_TARGET_ROOTFS=busybox` 额外纳入 boardtools 与 legacy rootfs；
- `clean` 通过 `remove_stage_stamps` 失效对应 stamp；
- `firmware` 前强制检查 `uboot/kernel/driver/rootfs/media`（有 recovery 时加 `recovery`）；
- `configure` 之外的直接 `make -C sysdrv` 仍遵守 `output/config/board.mk` 的单一配置源。

### 3.3 Hook 环境

旧实现用 `env -i` 手工列举 `HOOK_*` 和少量 `RK_*`，每次增加方案配置都要改
`hooks.sh`。现在继承所有已导出的 `RK_*`/`LF_*` 配置变量，再叠加固定 `HOOK_*` 上下文；
显式配置的 hook 文件缺失不再静默跳过。注意：`LF_WIFI_SSID`/`LF_WIFI_PSK` 仍不会写入
`config/*.mk`，但会随构建环境传给本地 hook 脚本（属于可信项目脚本）。

### 3.4 错误处理与全局状态

- `set -e` / 显式错误检查统一到脚本入口与工具脚本；
- shell 函数不再无条件修改全局 `IFS`、不再使用未声明全局变量作为跨函数隐式参数；
- 文件路径、数组参数统一引用，避免空格/空 glob；
- 失败分支不再 `exit 0` 或 `exit -1`；
- `mk-tftp_sd_update.sh`/`mk-fitimage.sh` 的固定格式输出有脚本级夹具回归。

## 4. 验证记录

以下为本次审计后实际执行的验证（时间：2026-12-24，主机 Linux）：

1. **配置解析**：16 个 `project/targets/BoardConfig-*.mk` 均通过
   `./build.sh --board <name> info`；生成配置中 `inputs/paths/board.mk/...` 正常。
2. **语法/格式**：`bash -n` 覆盖 `project/build.sh`、`project/rkflash.sh`、
   `project/scripts/**/*.sh`、`sysdrv/tools/pc/**/mkfs_*.sh`；`git diff --check` 通过。
3. **配置校验/分区**：
   - `BoardConfig-pico-sd.mk`（`rootfs:-:ext4` growup）配置解析成功，`ROOTFS_PART_SIZE=FAIL`
     且 `ROOTFS_PART_NUM=5` 不再误报；
   - `BoardConfig-pro-max-nand-uvc.mk`（SPI NAND/ubifs）得到
     `ROOTFS_PART_SIZE=0xD200000`、`UBOOT_NAND_PAGE_SIZE`/`BLOCK_SIZE` 按输入展开；
   - `get_partition_size`/`is_growup_partition` 调用后 `IFS` 保持原值。
4. **工具脚本**：
   - 用当前镜像目录生成 TFTP/SD 更新脚本，与修改前输出逐字节一致；
   - `mk-fitimage.sh` 以缺失文件/缺失参数调用返回非 0；用带缩进节点的 FIT 模板 +
     假 `mkimage` 验证 fdt/kernel/ramdisk/resource/preload 替换和 arm64 `arch` 替换正确；
   - 6 个 `mkfs_*.sh` 无参数调用均返回 1；`mkfs_erofs.sh` 用 `lz4` 参数生成 EROFS
     镜像经 `file` 确认为 LZ4 压缩。
5. **工具同步与环境**：
   - 修改源码后在板级 `pc/` 副本为旧内容的情况下执行 `./build.sh env`，确认
     `mk-fitimage.sh`/`mk-tftp_sd_update.sh`/`mkfs_ext4.sh` 自动同步；
   - `.env.txt` 按固定顺序重写且无重复：NAND 目标为 2 行（`mtdparts` / `sys_bootargs`），
     `sd_card` 目标追加由当前分区表派生的 `sd_parts` 共 3 行；
   - hook 环境测试脚本能看到导出的 `RK_*`/`LF_*` 与 `HOOK_*`/额外参数；
   - `./build.sh --board BoardConfig-pico-sd.mk tool` 在缺少 `config/` 时成功生成配置并把
     工具装到正确的板级工作目录。
6. **Stage 失效与重建**：
   - 在修改 stage 依赖/脚本后直接执行 `./build.sh firmware`，明确报告
     `uboot/kernel/driver/rootfs/media` 输入变化并返回非 0，未打包旧产物；
   - 随后按顺序重建 UVC 目标：`uboot`（约 9s）、`kernel`（约 25s）、`modules`
     （约 35s）、`rootfs`（约 30s）、`media`（约 15s），全部成功；
   - 再执行 `./build.sh --board BoardConfig-pro-max-nand-uvc.mk firmware` 成功生成
     `output/boards/pro-max-nand-uvc/image/update.img`（约 66MB，与重建前大小一致），
     `rootfs.img`/`oem.img`/`userdata.img` 为真实文件、无残留 `*.ubi`，`.env.txt`
     为确定性的分区/bootargs 两行、`tftp_update.txt`/`sd_update.txt` 内容与旧版格式一致。
7. **Fastboot/legacy 路径**：
   - `BoardConfig-pro-max-nand-fastboot.mk rootfs`（legacy BusyBox）构建成功，验证了
     legacy rootfs 输入纳入 stage 依赖后的重建；
   - 用现有 fastboot DTB/Image/resource 产物直接调用 `mk-fitimage.sh` 生成
     `rv1106-boot-tb.its` FIT 镜像成功，`mkimage -l` 确认 fdt/kernel/ramdisk/resource
     四项数据大小/哈希正确，且 `preload_none` 跳过逻辑生效；`mkfs_erofs.sh` 压缩参数
     已单独验证生成 LZ4 EROFS；
   - 完整 `BoardConfig-pro-max-nand-fastboot.mk all` 在本机被缺失的 `scons`（U-Boot
     MCU/rkbin 阶段前置，`build-depend-tools.txt` 已列出）阻塞，属于宿主机环境依赖，
     不是本次脚本修改引入的失败；UVC 目标不依赖该步骤。
8. **烧写脚本**：`./rkflash.sh bogus` 返回未知目标错误；`./rkflash.sh loader
   /nonexistent` 返回镜像不存在；默认无设备时 `upgrade_tool` 失败返回非 0。
9. **清理与 stamp 集成验证**：在 `BoardConfig-pico-sd.mk` 的板级输出中放入伪造的
   `kernel.stamp`/`driver.stamp`/`media.stamp` 并执行
   `./build.sh --board BoardConfig-pico-sd.mk clean kernel`：命令成功（此前因残留/损坏的
   `kernel_src` 工作树会失败），`kernel.stamp`/`driver.stamp` 被删除，`media.stamp`
   保留，`kernel_src` 工作树被清理；随后已恢复 UVC 配置兼容符号链接。本次未执行
   破坏性 `clean all`，避免删除现有输出。
10. **第二轮硬编码/多来源验证**：
    - 16 个 target 再次全部通过 `info`；`sysdrv`/`media`/`uvc app` 的
      `ARCH`/`LIB_TYPE`/`CFLAGS` 均由 `project/mk/toolchain.mk` 输出一致结果
      （app 已补回 `-march=armv7-a`）；`sysdrv` 重建 `kernel` 后 `firmware` 按新
      stamp 校验正常（重建 `uboot`/`rootfs`/`media` 后最终打包通过，见下条）；
    - `./build.sh --board BoardConfig-pro-max-nand-uvc.mk config` 生成的
      `linux.fragments`/`uboot.fragments` 与 Make 的
      `KERNEL_CFG_FRAGMENT_PATHS`/`UBOOT_CFG_FRAGMENT_PATHS` 逐项一致；
    - `RK_BOOT_MEDIUM=sd_card` 下 app 参数得到 `RK_APP_BOOT_MEDIA=sd_card`；
    - `BoardConfig-pico-sd.mk env` 生成 3 行 `.env.txt`，其中 `sd_parts` 与首行当前
      分区表一致；UVC NAND `env` 生成 2 行；`KERNEL_PATCH_DIR`/`UBOOT_PATCH_DIR`/
      `BUILDROOT_VER` 均由 `project/mk/versions.mk` 派生；
    - 完成 `uboot/rootfs/media` 重建后，UVC `firmware` 打包通过（`update.img` 约
      66MB，`.env.txt` 为两行，`stage/rootfs` 使用导出的 `SYSDRV_DIR_OUT_ROOTFS`）。
11. **第三轮繁复实现精简验证**：
    - 重构前后当前 UVC target 的 `resolved.mk`/`manifest.txt`/`linux.fragments`/
      `uboot.fragments`/`rootfs.overlays` 逐字节一致；16 target `info`、`help`、
      未知命令及 `config` 命令分发正常；
    - 分区 `partition_lookup_size` 的 env/rootfs/growup/missing/A-B 查询断言通过，
      调用后 `IFS` 不变；`config_model` 的 solution 路径校验/hook/分区表测试通过；
    - `sysdrv` / `media` / `uvc app` Makefile 参数解析正常，`make -C sysdrv printvars`
      得到 `ARCH=arm`、`TARGET_ROOTFS=buildroot`、`BOOT_MEDIUM=spi_nand`；临时目录验证
      共享 strip 宏可执行并移除 media 模式的 `lib*.la`；
    - 恢复 media `RK_MEDIA_CHIP` 导出后重建完整 `media` 成功，随后 UVC `firmware`
      打包通过，生成约 66MB `update.img` 及真实文件 `oem.img`/`rootfs.img`/`userdata.img`。
12. **第四轮 sh/mk 逻辑收敛验证**：
    - `config` 产物中 `manifest.txt`/fragments/overlays 与第三轮一致，`resolved.mk`
      仅移除了已废弃的 `RK_KERNEL_CMDLINE_FRAGMENT`；16 target `info` 通过；
    - `make -C sysdrv printvars`/`info`/`help`、`make -C media info`、UVC app 参数解析
      通过；`./build.sh help`/`check` 正常，普通构建不再自动执行依赖扫描；
    - 分区与 `config_model` 断言通过；`bash -n`、`git diff --check` 通过；
    - 重建完整 `media`、`uboot`、`kernel`、`modules`、`rootfs` 后 UVC `firmware`
      打包成功，生成约 66MB `update.img`，`.env.txt` 为 2 行（执行 `config` 后仍为
      2 行），`rootfs.img` 为真实文件；hook 环境测试通过。

> 说明：本次没有重新烧写板子；之前已烧写的 UVC 固件运行验证（CDC-NCM 固定 MAC、
> 内核、Buildroot、ST7565、ADB、UVC 模块）仍有效。当前主机无 `scons`，只在
> fastboot MCU 构建和 `check` 提示中体现，不影响 UVC 目标。

## 5. 当前仍存在的设计限制与后续建议

以下项目是本次审计确认的风险点，但为了保证改动可验证、范围可控，未在本次做
破坏性改造，后续可按优先级处理：

1. **并发构建没有板级锁**：同一 `<board-id>` 同时启动两个 `build.sh` 可能互相覆盖
   `pc/`、staging 和 stamp。建议每次构建使用独立输出目录，或后续增加
   `flock output/boards/<id>/.build.lock`。
2. **stage 依赖覆盖范围与性能权衡**：
   - `kernel`/`uboot` 依赖目前仍按 glob 包含全部板级 DTS/fragment（跨板修改会让所有
     板 kernel stamp 失效，安全但偏保守）；
   - `media` stage 只散列 `media/Makefile*`、`media/cfg/cfg.mk` 与组件 Makefile，不散列
     `media/` 下全部 C 源码/预编译库；修改媒体源码后需要显式 `./build.sh media`
     （不会自动被 `firmware` 检出）；
   - `driver` 依赖散列整个 `sysdrv/drv_ko/`（约 600MB，含构建产物，约 0.7s），后续可
     改为仅散列 git 跟踪源文件或显式源文件扩展名以降低开销；
   - 解压后的 Buildroot 源码树内部修改不纳入散列（约定不要改解压树，使用
     `project/buildroot` 与 `project/patches/buildroot`）；
   - `hash_stage_paths` 按文件内容散列，不单独记录软链接目标元数据/权限变化。
3. **架构支持**：已统一 `KERNEL_DTB`/DTS 搜索子目录、kernel 构建目标、mkimg/recovery
   arm64 镜像名与 `build-dtb.sh` 的 rockchip DTS include；U-Boot 当前 vendor 基线与
   `uboot.mk`/`build-dtb.sh uboot` 的 `arch/arm` 路径仍面向当前 ARM32 板型
   （RV1106/RV1103），新增 arm64 U-Boot 板前再泛化。
4. **内核 `menuconfig` 与 fragment 的关系**：`kernelconfig` 从基础 defconfig 开始并
   写回 defconfig，不自动合并板级/方案 fragment；fragment 在正式 kernel 构建时合并并
   可覆盖 defconfig。修改重叠选项时应同时检查 fragment。
5. **Buildroot `buildrootconfig`**：与上类似，`buildrootconfig` 以基础 defconfig
   为起点，fragment 在构建阶段合并；kernel 构建菜单外的选项不会自动写进 fragment。
6. **vendor 打包工具**：`tools/linux/Linux_Pack_Firmware/mk-update_pack.sh` 等原厂脚本
   带有自己的 `IFS` 全局使用和失败时交互等待逻辑；它们属于外部打包工具，本次只从
   调用侧做输入/路径校验，未重写。
7. **归档应用**：`project/app/archive/wifi_app/` 等历史应用仍引用旧的
   `./build.sh app` / 项目 Web 配置约定；它们不在当前板级构建链中，按 backlog
   归档处理，不纳入本审计修复范围。

## 5.1 第二轮审计：硬编码与多来源语义

第二轮专门检查“同一事实在多个文件/命令里各写一份”导致的漂移风险；确认并修复的问题：

| 多来源/硬编码问题 | 实际影响 | 修复 |
| --- | --- | --- |
| `project/app/Makefile.param` 读取不存在的 `RK_BOOT_MEDIA`，而 storage profile/其他子系统都用 `RK_BOOT_MEDIUM` | app 构建的 `RK_APP_BOOT_MEDIA` 永远为空，SD/NAND 条件失效 | 改为 `RK_BOOT_MEDIUM`，并统一使用共享 `PROJECT_SUPPORTED_BOOT_MEDIA` |
| `RK_BOOT_MEDIA`/chip 支持列表在 sysdrv/media/app 三处手写，且 sysdrv/app 列表漏了 `sd_card` | 不同子系统对合法 chip/启动介质判断不一致 | 在 `project/mk/common.mk` 定义 `PROJECT_SUPPORTED_CHIPS`、`PROJECT_SUPPORTED_BOOT_MEDIA`，三处统一 `filter` 判断并包含 `sd_card` |
| toolchain 前缀→libc/arch/CFLAGS 映射在 `sysdrv/Makefile.param`、`media/Makefile.param`、`project/app/Makefile.param` 三份复制，且 app 的 CFLAGS 已缺少 `-march=armv7-a` | 同一工具链在不同子系统编译选项不一致 | 新增 `project/mk/toolchain.mk` 作为唯一映射；三处只设置 `TOOLCHAIN_PREFIX` 并读取 `TOOLCHAIN_{LIB_TYPE,ARCH,CFLAGS}` |
| Buildroot 版本 `2025.02.21` 分别硬编码在 `project/build.sh` 与 `sysdrv/mk/config.mk`；kernel/U-Boot patch 版本目录也硬编码 | 升级版本时 shell 与 Make 路径可能指向不同目录 | 新增 `project/mk/versions.mk`（同时可被 bash `source` 和 Make `include`），统一 `BUILDROOT_VERSION`/`PROJECT_KERNEL_VERSION`/`PROJECT_UBOOT_VERSION`；`BUILDROOT_VER`/patch dir 均由它派生 |
| `sysdrv/mk/config.mk` 另写了一套 rootfs bootargs/`root=` 逻辑（`KERNEL_CMDLINE_FRAGMENT`） | 与 `partitions.sh` 生成的 `SYS_BOOTARGS` 形成第二来源，容易漂移 | 删除该段重复计算；`KERNEL_CMDLINE_FRAGMENT` 仅作为 `RK_KERNEL_CMDLINE_FRAGMENT` 的展示/兼容镜像，实际 bootargs 只来自 `SYS_BOOTARGS` |
| `build_env` 硬编码旧 SD 分区 `sd_parts=mmcblk0:16K@512(...),...` | 与当前 storage profile 分区表不一致（且非 SD 板也写入） | 删除硬编码；仅 `RK_BOOT_MEDIUM=sd_card` 时从当前 `RK_PARTITION_CMD_IN_ENV` 生成 `sd_parts=mmcblk1:...`，与 `.env.txt` 首行保持一致；NAND 目标 `.env.txt` 为两行 |
| `RK_PROJECT_PATH_FASTBOOT` 固定为 `build/out/fastboot`，而 solution 通过 `RK_SOLUTION_KERNEL_OUTPUT_DIR` 声明目录 | 换 solution 输出目录时 kernel 输出与 hook 输入可能不一致 | `build.sh` 由 `RK_SOLUTION_KERNEL_OUTPUT_DIR` 派生该路径；kernel/recovery 输出、MCU overlay、hook 共用同一路径 |
| `RK_PROJECT_PATH_MEDIA`/`RK_PROJECT_PATH_SYSDRV` 重复拼 `RK_WORK_DIR/...`；rootfs 输出路径在 shell 与 Make 各自拼装 | 派生路径有多份来源 | 改为复用 `RK_MEDIA_OUTPUT`/`SYSDRV_OUT_DIR`；`build.sh` 导出 `SYSDRV_DIR_OUT_ROOTFS`，Make 用 `?=` 兼容直调，`stages/rootfs.sh` 直接使用该变量 |
| fragment 路径解析在 shell `write_board_config_mk` 与 Make `config.mk` 各写一份，shell 回退硬编码 `arch/arm/configs`，且 uboot fragment 不查 project-relative 路径 | 非 ARM 架构或 solution 提供的 uboot fragment 在 `linux.fragments`/`uboot.fragments` 中路径错误 | shell 解析回退改为 `arch/${RK_ARCH:-arm}/configs`，补 absolute/project/board/vendor 同序解析；已用当前 target 对比生成结果与 Make `KERNEL_CFG_FRAGMENT_PATHS`/`UBOOT_CFG_FRAGMENT_PATHS` 一致 |
| `arm`/`arm64` 路径和镜像名散落在 kernel.mk/mkfit/mkimg/recovery/build-dtb/board/config.mk | `arm64` 下 `KERNEL_DTS_SRC` 找不到 `dts/rockchip`、kernel.mk 仍请求 `zImage`、mkimg/recovery 镜像名不一致 | 统一 `KERNEL_DTS_ARCH_SUBDIR`、`KERNEL_VENDOR_DTS_DIR`、`KERNEL_DTB`；kernel.mk 按 ARCH 选 `zImage Image.gz` 或 `Image Image.gz`；mkimg/recovery arm64 统一使用 `Image`；build-dtb 增加 rockchip DTS include；board.sh 显示同规则 |
| `project/boards/rv1103/common/common.mk` 与 rv1106 版本复制同一组 arch/chip/toolchain/misc 默认值 | 家族默认值存在两份 | rv1103 文件改为 source rv1106 canonical 文件，保留 `RK_CHIP=rv1106` 历史 alias 语义 |
| `package.sh` SPI NAND 物化镜像与 OTA 默认使用硬编码 `oem.img`/`rootfs.img` | 与实际分区名（`GLOBAL_OEM_NAME`/`GLOBAL_ROOT_FILESYSTEM_NAME`）可能漂移 | 改为使用全局分区名变量 |
| `project/mk/common.mk` 重复写两遍 `RK_JOBS` 为空/0 的回退逻辑 | 维护重复 | 合并为一次 `ifeq ($(filter-out 0,$(RK_JOBS)),)` 回退 |

仍保留但已明确边界的重复/硬编码（后续可选重构）：

- 存储介质→设备节点/分区变量/挂载方式在 `partitions.sh`、`sysdrv/mk/config.mk`、
  `mk-tftp_sd_update.sh`、`S20linkmount_mount_part.sh` 中仍分别实现（当前 5 种介质
  语义一致；跨层共享需要把运行时 shell 模板也纳入生成）。
- `media/cfg/cfg.mk` 仍保留媒体组件开关的 `?=` 默认值（可由 BoardConfig 覆盖）；
  `sysdrv/cfg/cfg.mk` 已不再提供 EVB 的 kernel/U-Boot/分区回退，只在无 BoardConfig
  的显式直接 make 场景保留 chip/toolchain 名称兜底。
- `sysdrv/Makefile.param`、`media/Makefile.param`、`project/app/Makefile.param` 仍保留
  各自历史变量别名和导出（vendor 组件 Makefile 依赖这些名字），但公共 `MAROC_*`
  拷贝/打包/strip 宏已统一到 `project/mk/macros.mk`。
- `project/buildroot/configs/*_defconfig` 必须按 Buildroot 规范自带工具链绝对相对路径
  与 prefix；这是 Buildroot `BR2_EXTERNAL` 的数据文件，无法从 `toolchain.mk` 导入。
- 调试脚本默认板地址 `172.32.0.93` 仍在 `board-common.sh`/帮助文本中体现；属于网络
  调试约定，不参与固件构建。
- U-Boot 当前 vendor 基线（2017.09/RV1106）仍以 ARM32 为主，`uboot.mk`/
  `build-dtb.sh uboot` 的 `arch/arm` 路径及 `boot4recovery.its` 默认架构尚未做
  arm64 泛化。

## 5.2 第三轮审计：繁复/冗余实现精简

第三轮聚焦实现层重复、无用变量/宏和重复解析逻辑，在不改变构建行为的前提下做了以下精简：

| 繁复点 | 处理方式 | 验证 |
| --- | --- | --- |
| `config_model.sh` 中 6 个 `solution_add_*` 函数各自重复“取路径/存在性校验/报错/相对路径/append_var” | 抽取 `solution_add_path` 通用函数，原函数保留为一行语义包装；错误信息和导出变量保持不变 | 当前 target 的 `resolved.mk`/`manifest.txt`/`linux.fragments`/`uboot.fragments`/`rootfs.overlays` 与重构前逐字节一致；16 target `info` 通过 |
| `partitions.sh` 中 `partition_name_exists`、`get_partition_size`、`is_growup_partition` 三处重复解析 `GLOBAL_PARTITIONS` | 新增单一 `partition_lookup_size`，其余函数复用；仍保留 `local IFS=,` 与 A/B 后缀语义 | 单元断言 env/rootfs/growup/missing/rootfs_a/rootfs_b 查询结果与原语义一致，调用后 `IFS` 不变 |
| `build.sh` 中 `PC_MANAGED_SCRIPTS` 与 `PC_REQUIRED_TOOLS` 两份几乎相同的工具名单 | 从 `PC_MANAGED_SCRIPTS` 自动派生 required 列表（去目录取 basename） | 构建参数/工具同步路径仍正常，firmware 成功 |
| `sysdrv/Makefile.param`、`media/Makefile.param`、`project/app/Makefile.param` 三份重复的 `MAROC_COPY_PKG_TO_*`、`MAROC_PKG_RELEASE`、`MAROC_PKG_CHECK_PREBUILT`、`MAROC_STRIP_DEBUG_SYMBOL` 宏 | 新增 `project/mk/macros.mk` 统一实现（strip 的交叉前缀/参数/元数据清理由各子系统变量配置）；各 param 只保留各自 API 别名与少量变量映射 | 三个子系统 Make 解析通过；临时目录验证 strip 宏可用并按 media 模式移除 `lib*.la`；重建 `media` 通过 |
| `sysdrv/mk/config.mk` 遗留未消费变量：`OUTPUT_ROOTFS_SOURCE_DIR`、`OUTPUT_ROOTFS_TOOLS_DIR`、`OUTPUT_FASTBOOT_IMAGE_PATH`、`SYSDRV_KERNEL_UPDATE_DTB`、`ENABLE_EMMC`、`RUNTIMELIB_DIR`、`SYSDRV_UBOOT_ENV_CFG_FILE`；`sysdrv/cfg/cfg.mk` 的 `TINY_ROOTFS_BUSYBOX_CFG`；`sysdrv/Makefile.param` 的 `SYSDRV_KERNEL_UPDATE_DTB` | 已确认无引用后删除 | `make -C sysdrv` 变量解析与 kernel/firmware 构建正常 |
| 未使用的 `MAROC_MOVE_PKG_TO_SYSDRV_OUTPUT`、`MAROC_MOVE_PKG_TO_APP_OUTPUT` 宏 | 删除死代码 | 全局搜索无调用，构建解析正常 |
| `build_mkimg`/`build_tftp_sd_update` 内部重复调用 `finish_build`（实际不会产生 stage stamp，只重复打印成功并 `cd`） | 删除嵌套 `finish_build`；由调用者/真正阶段函数负责收尾 | firmware 重新打包通过 |
| `project/build.sh` 的命令解析 case 与两段只读/跳过配置的 case 名单各自维护，新增命令容易漏改副作用规则 | 改为 `COMMAND_HANDLER`/`COMMAND_TAKES_ARG`/`COMMAND_READONLY`/`COMMAND_SKIP_BOARD_CFG` 元数据表，解析和副作用判断共用一份定义 | 16 target `info`、`config`、`help`、未知命令及 UVC 构建流程行为一致 |
| `write_board_config_mk` 中 kernel/uboot fragment 解析各写一份相同优先级查找 | 抽出 `resolve_fragment_path`/`write_fragment_list`；生成的 `linux.fragments`/`uboot.fragments` 与重构前逐字节一致 | 当前 UVC 配置产物对比通过；16 target `info` 通过 |
| `config_model.sh` 中 module loader/hook 重复文件校验，`set_partition_table` 的 `PARTITION_FS_ORDER` 与无排序分支重复拼 `fs_cfg` | 抽 `solution_resolve_path` 共用校验和错误文案；分区表先计算顺序索引再统一生成 `fs_cfg` | 配置产物逐字节一致；错误文案与顺序语义保持不变 |
| `package.sh` 中 update/unpack/factory 使用全局临时变量，`build_tftp_sd_update` 为 `sd_card` 写重复双分支 | 改为函数内 `local`；将 SD 介质值归一化后统一调用 | 调用路径/命令参数不变；firmware 打包通过 |
| `sysdrv/cfg/cfg.mk` 的 EVB kernel/U-Boot/分区兜底与 BoardConfig profile 并存；`sysdrv/mk/config.mk` 对缺失 `BOOT_MEDIUM`/`LF_TARGET_ROOTFS` 静默回退到 emmc/busybox | 删除 EVB 兜底，仅保留 chip/toolchain 名称兜底；缺失关键配置改为明确报错，强制由生成的 `board.mk` 提供 | 当前 target `make -C sysdrv printvars`、media/app 解析、重建 `media` 和最终 `firmware` 均通过 |

仍可继续后续精简（非正确性问题）：

- `stage_dependency_fingerprint` 的路径清单仍较长，可按 stage 描述表进一步压缩；
- 存储介质语义在 shell/Make/板端模板多层各有一份（见 5.1 节）；
- `media/cfg/cfg.mk` 的组件默认开关与 BoardConfig/feature profile 仍分属两层，若需要进一步收敛可改为显式 profile 表。

## 5.3 第四轮审计：继续减少无谓的 sh/mk 逻辑

第四轮进一步删除重复能力与历史兜底，让每一层只保留必要职责：

| 繁复/多余逻辑 | 处理方式 | 验证 |
| --- | --- | --- |
| `sysdrv` 同时保留一套 shell 已不使用的 rootfs 镜像打包逻辑：`rootfs_ubi/ext4/jffs2/squashfs/erofs/initramfs` 目标、`SYSDRV_ROOTFS_*` 选择、`ROOTFS_PART_SIZE/NUM`、`ENV_PART_SIZE/OFFSET`、`get_part_info.sh` 调用与工具拷贝 | 删除整条 legacy rootfs 镜像打包和分区大小查询链；`sysdrv rootfs` 只负责准备/构建 rootfs 树，镜像统一由 `project/scripts/lib/mkimg.sh` 生成；删除 `get_part_info.sh` | `make -C sysdrv printvars/info/help` 与 `build.sh rootfs` 正常；重建 `rootfs` 和 `firmware` 通过 |
| `sysdrv/mk/config.mk` 重复定义 `SYSDRV_JOBS`、无用的 `SYSDRV_LIB_TYPE ?= glibc`、`RK_*` 多层 `ifneq` 映射和空值分支 | `SYSDRV_JOBS` 仅由 `Makefile.param` 统一处理；映射改为直接 `$(or ...)`/赋值；删除 `SYSDRV_ROOTFS_*`、`CONFIG_SYSDRV_PARTITION`、mkfs 工具别名和 `SYSDRV_ROOTFS_OUT_IMAGE` | `make -C sysdrv printvars VARS=...` 输出正常；UVC 全阶段重建通过 |
| `stage_config_fingerprint` 为每个阶段维护独立的变量白名单（约 70 行），容易与新增配置漏同步 | 删除按阶段变量白名单；所有 stage stamp 的配置列统一使用 `board_config_fingerprint`（整份 `inputs.mk` + `paths.mk` 摘要），阶段输入列继续按源文件计算 | 当前 UVC 重建后 5 个输入阶段 stamp 首列一致；firmware 校验通过 |
| `project/build.sh` 每次构建都自动执行宿主依赖扫描；`board.sh` 的 `build_check_power_domain` 通过多次 `dtc/grep/eval` 解析 DTB 并在 `info`/`allsave` 中输出冗长提示并产生临时文件 | 删除 `build_check_power_domain`；宿主依赖检查只在显式 `./build.sh check` 时执行；清理 usage 辅助函数里无意义的 `finish_build` 调用 | `help`/`info`/`check`/`config` 及全部 16 target `info` 通过；普通阶段构建日志不再重复检查 |
| `media/rockit`、`media/isp`、`media/ive` 内部再次递归构建依赖组件，`media/samples/*` 又反向递归调用顶层 `media_libs`，与 `media/Makefile` 的依赖图重复并存在并行竞争风险 | 删除组件和 samples 内的反向递归依赖，只在 `media/Makefile` 保留单一组件依赖图 | 删除最终 media 输出后重建完整 `media` 成功并打包 firmware 通过 |
| `partitions.sh` 对每种介质重复拼 root 设备路径；bootargs 解析使用多个 `echo|cut` 子进程；`__PREPARE_BOARD_CFG` 还会提前向 `.env.txt` 写一行再被 `build_env` 覆盖；`RK_KERNEL_CMDLINE_FRAGMENT` 仅为旧展示兼容变量 | 合并介质分支复用设备前缀；改用纯 Bash 参数展开解析分区；让 `build_env` 成为 `.env.txt` 唯一写入方；删除 `RK_KERNEL_CMDLINE_FRAGMENT` 的导出、config 映射和显示 | 当前 UVC `resolved.mk` 仅少该兼容变量，`.env.txt` 始终两行且执行 `config` 后不再被截成一行；分区断言通过 |
| 其它死变量/重复分支：`project/app/Makefile.param` 的未使用 `RK_APP_TOOLS_MKFS_*`、`media/Makefile.param` 的 `RK_MEDIA_NEED_INSTALL_ROOT_DIR_NAME`、`build.sh` 的未使用 WiFi 配置路径、`hooks.sh` 重复传入已导出 `RK_*`、`package.sh` OEM 目录重复创建 | 删除/合并；hook 仍显式传递未导出的内部 staging 路径 | `hooks.sh` 环境测试通过；`firmware` 打包通过 |

仍可继续后续整理（非正确性问题）：

- stage 依赖摘要目前仍按硬编码路径数组维护，可抽成 stage 描述表；
- 存储介质→设备节点/挂载参数语义仍跨 shell 与板端模板各有一份（见 5.1 节）；
- `media/cfg/cfg.mk` 与 board/feature profile 仍为两层默认开关来源。

## 6. 结论

本次审计确认并修复了构建系统中影响正确性的主要问题，重点包括：

- 工具脚本副本过期导致“源码已修复但构建仍用旧逻辑”的系统性风险；
- stage stamp 漏检 `driver`/legacy rootfs、clean 后 stamp 残留导致旧产物打包；
- Fit/TFTP/mkfs/partitions/rootfs 组装脚本的参数校验、引用、全局 `IFS` 和静默失败；
- U-Boot kconfig 工具在清理后无法重建、内核/分区 Makefile 的死校验与清理范围错误；
- env 文件重复追加、userdata 旧文件残留、SPI NAND 镜像物化、WiFi 环境变量清理等
  实际打包/配置问题。

修复后的脚本已通过静态检查、脚本夹具和 UVC 目标阶段重建验证；剩余限制主要属于
性能优化、ARM64 泛化或历史遗留清理，已在第 5 节明确列出。

---

**文档导航**：[文档首页](../README.md) · [入门指南](../getting-started/README.md) · [定制开发](../customization/README.md) · [深入参考](../reference/README.md) · [专题研究](../topics/README.md) · [工程历史](README.md)
