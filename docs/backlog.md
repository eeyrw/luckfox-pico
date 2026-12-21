# SDK 工程整理 Backlog

状态说明：`[ ]` 未开始，`[~]` 进行中，`[x]` 已完成。

## P0：高收益、低风险

- [x] **P0.1 拆分 `project/build.sh`**
  - 将参数分发、公共工具、板级选择、Buildroot/内核配置、rootfs 组装、镜像打包拆成独立模块
  - 去掉 `eval "${option}"` 动态分发
  - 修正错误分支里的 `exit 0`，确保失败返回非 0
- [x] **P0.2 隔离 legacy rootfs 路径**
  - Buildroot、busybox、custom 三套 rootfs 路径不要继续混在主流程里
  - legacy 逻辑集中到明确目录/开关，默认 Pico Max Buildroot 流程不依赖
- [x] **P0.3 收敛 rootfs 组装逻辑**
  - 统一 `__PACKAGE_ROOTFS` / `__PACKAGE_OEM` / `__PACKAGE_USERDATA` / overlay / coredump / post clean
  - 已将组装逻辑拆入 `project/scripts/lib/rootfs.sh` 和 `package.sh`
  - legacy `rootfs_script.tar` 中不与 Buildroot 冲突的文件已迁入 `external/board/luckfox/rootfs-overlay`
  - Buildroot 模式不再重复解压 legacy rootfs/toolchain runtime 文件；busybox/custom 模式保留旧逻辑
- [~] **P0.4 精简 BoardConfig**
  - 已完成重复项分析：15 个板级配置的“完全相同的全局赋值”只有 4 项，其余多为分组重复
  - 由于 BoardConfig 同时被 shell `source` 和 GNU make `-include`，安全复用需要改为由 build.sh 生成合并后的 `.BoardConfig.mk`
  - 收益相对有限且会改变 `.BoardConfig.mk` 语义，暂缓到 P1 评估
- [x] **P0.5 统一分区解析**
  - 新增 `sysdrv/tools/pc/toolkits/partition_common.sh` 作为唯一分区解析实现
  - `build.sh` 和 `get_part_info.sh` 都复用该实现
  - `get_part_info.sh` 不再依赖 `bc`，统一输出十六进制偏移

## P1：中期结构整理

- [ ] 抽出 `sysdrv/Makefile.param`、`project/app/Makefile.param`、`media/Makefile.param` 的公共宏到统一 `project/mk/common.mk`
- [ ] 将 `sysdrv/Makefile` 按 uboot/kernel/buildroot/busybox/rootfs/tools 拆成 include 文件
- [ ] 镜像源选择从构建时静默修改 `.config` 改为显式配置或 fragment
- [ ] 预编译库、工具链、源码和资源包边界整理（下载/安装脚本或 Git LFS）
- [ ] 合并根目录重复文档和更新记录

## P2：长期架构优化

- [ ] app/media 构建和 rootfs/oem 组装接入 Buildroot package 或 post-image 流程
- [ ] 板级 DTS/DTSI 从 vendor kernel 树中分离维护，降低内核升级冲突
- [ ] 评估移除/归档不再维护的 legacy busybox/custom rootfs 构建路径
