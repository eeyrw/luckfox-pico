# 定制开发文档

已经完成 [入门指南](../getting-started/README.md) 的编译/烧写后，再从这一组文档开始改配置、
改内核、改设备树或新增板子。

## 我该改哪一篇？

| 你的目标 | 文档 | 要点 |
| --- | --- | --- |
| 改板型组合、存储分区、feature、solution | [配置系统入门与速查](configuration.md) | 先判断要改哪一层，别直接改 `sysdrv/source/` |
| 增删内核配置项、改 fragment | [修改内核配置](kernel-config.md) | `kernelconfig` 改的是 base defconfig，fragment 需要单独维护 |
| 改引脚、外设、I2C/SPI/USB 节点或加载 DTBO | [修改设备树](device-tree.md) | DTS 源文件放 `project/boards/`；改完要重建 kernel + firmware |
| 增删 Buildroot 软件包、rootfs 大小裁剪 | [修改 Buildroot 配置](buildroot-config.md) | 不要修改解压后的 Buildroot 源码树 |
| 分析固件变大原因/各包占用 | [Buildroot 体积分析](buildroot-size.md) | 先用工具看占用，再决定裁哪个包 |
| 编译和部署自己的程序 | [应用开发与部署](applications.md) | UVC solution 会自动打包/自启；其他应用独立部署 |
| 理清产品方案、内核 patch、overlay、应用的关系 | [应用方案（solution）](solutions.md) | solution 是把整套方案打通的纵向切片 |
| 理解 `/oem` 分区里装了什么 | [OEM 分区与 /oem](oem-partition.md) | 驱动模块、媒体库、IQ 文件等通常在 `/oem` |
| 新增一块板或新产品组合 | [板级移植指南](porting-new-board.md) | 从硬件事实、DTS、存储、patch 到 bring-up 的完整步骤 |

## 推荐的修改闭环

1. 修改配置/源码（在正确的层级，通常不是 `sysdrv/source`）；
2. 运行最短重建命令（见 [编译与烧写](../getting-started/build-and-flash.md#3-编译) 的表格）；
3. 运行 `./build.sh firmware`；
4. 按 [检查最终设备树与配置](../getting-started/inspect-build-output.md) 检查；
5. 烧写或在线更新，在板端确认（`cat /proc/cmdline`、`/proc/device-tree`、启动日志等）。

## 先记住三条

- `sysdrv/source/` 是 vendor 只读基线；要改源码，使用 `project/patches/` 或 solution 的 patch。
- 只改了 `kernel` 或 `rootfs`，还必须重新 `firmware` 才会进入 `boot.img`/`update.img`。
- 不确定改哪一层时，先看 [配置系统入门](configuration.md#1-配置文件放在哪里)。
