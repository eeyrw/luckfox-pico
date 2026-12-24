# 深入参考与排错

这一组文档面向**已经跑通编译/烧写，需要排查问题或理解构建系统内部实现**的读者。
第一次接触项目时不需要先读；遇到具体问题时按需查即可。

## 按需查阅

| 你遇到的情况 | 看这篇 |
| --- | --- |
| 编译、烧写、启动或某个功能报错 | [常见问题与排错](troubleshooting.md) |
| 256M 板子 `htop` 只看到约 180M 内存 | [内存布局与 CMA 预留](memory-layout.md) |
| 选 ISP/VI/VPSS/VENC/RGA/RVE/NPU/OSD、查各单元 API/编程要点或优化性能、内存 | [SoC 加速器选型与最佳实践](soc-acceleration-best-practices.md)（详细编程要点见 §10） |
| 想知道一个构建阶段到底读取什么、输出什么、在哪里 | [构建流程详解](build-flow.md) |
| 想找 `project/` 下的脚本、配置和方案目录 | [project/ 目录说明](project-layout.md) |
| 想找 `sysdrv/` 下的内核、U-Boot、驱动和工具 | [sysdrv/ 目录说明](sysdrv-layout.md) |
| 想查看最终 DTB、`.config`、`.env.txt`、镜像内容 | [检查最终设备树与配置](../getting-started/inspect-build-output.md) |

## 相关外部目录文档

- [media/ 媒体 SDK 说明](../../media/README.md)
- [project/patches/README.md](../../project/patches/README.md)
- [SDK 更新日志](../../UPDATE_LOG_CN.md)

## 排错的基本原则

1. **先确认你在看“源码”还是“编译后的最终产物”**：DTS 源文件 != 最终 DTB，
   defconfig != 最终 `.config`，BoardConfig != `.env.txt`。
2. **看 `/proc` 和启动日志**：板端 `cat /proc/cmdline`、`/proc/device-tree`、
   `/proc/config.gz`、`dmesg` 是最终事实。
3. **先最小重建**：改了 DTS 就 `kernel + firmware`，改了 overlay 就 `rootfs + firmware`，
   不要一上来就 `clean all`。
4. **检查 stage stamp**：`firmware` 报错提示哪个阶段过期，按提示重建即可，不要绕过。
5. **不要直接修改 vendor 源码树**，否则 patch 和工作区状态会混乱。
