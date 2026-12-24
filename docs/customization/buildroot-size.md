# Buildroot 体积分析工具

> **读前提示**：当固件/rootfs 体积变大，或想确认某个软件包占了多少空间时看这篇。
> 先按 [修改 Buildroot 配置](buildroot-config.md) 了解包和 fragment 的组织方式。

`tools/size_profile.py` 是宿主机 Python 3 脚本，用于统计 Buildroot 产物中
rootfs 的占用，并按 **package / 文件 / 目录** 给出排名。

## 数据来源

- 工具自动发现板级隔离的 Buildroot 输出目录
  `output/boards/<board-id>/build/buildroot/buildroot-*/output/`（仍兼容旧的
  `sysdrv/source/buildroot/...` 路径）；也可用 `OUTPUT_DIR` 显式指定。
- 默认分析该 `output/target/` 目录中的实际文件。
- 使用 `output/build/packages-file-list.txt` 将文件归属到 Buildroot package；
  如果该文件不存在，则自动回退读取 `output/build/*/.files-list.txt`。
- 指定 `--rootfs-tar` 时改为分析 `output/images/rootfs.tar`（也支持 `.tar.gz`
  等 tarfile 可识别的压缩格式）。
- 未出现在 package 文件清单中的文件（overlay、应用/媒体库、运行时生成的
  `.pyc` 等）归入 `(unattributed)`。

统计口径：

- 只统计普通文件大小，目录和符号链接记为 0 字节。
- 硬链接按 inode 去重，只计算一次。
- 目录占比按 `--dir-depth` 截断路径聚合，默认深度为 2。

## 用法

脚本在 SDK 根目录下会自动寻找 Buildroot 的 `output` 目录：

```bash
# 自动发现当前板 Buildroot output，分析 output/target
python3 tools/size_profile.py

# 显示 package / 文件 / 目录各前 30 项
python3 tools/size_profile.py --top 30

# 显示全部条目
python3 tools/size_profile.py --top 0

# 分析 rootfs.tar
python3 tools/size_profile.py --rootfs-tar

# 显式指定 Buildroot output 目录
python3 tools/size_profile.py /path/to/buildroot/output --top 20

# 导出完整 JSON（包含所有 package、文件和目录）
python3 tools/size_profile.py --rootfs-tar --json > size-report.json

# 调整目录聚合深度
python3 tools/size_profile.py --dir-depth 3 --top 20
```

## 常用选项

| 选项 | 说明 |
| --- | --- |
| `OUTPUT_DIR` / `-o, --output-dir DIR` | Buildroot `output` 目录，省略时自动检测 |
| `--file-list PATH` | 指定 package 文件清单，默认 `OUTPUT_DIR/build/packages-file-list.txt` |
| `--rootfs-tar [PATH]` | 分析 tar 包；不写 PATH 时使用 `OUTPUT_DIR/images/rootfs.tar` |
| `--dir-depth N` | 目录统计聚合深度，默认 2 |
| `--top N` | 文本输出每节显示前 N 行；0 表示全部，默认 15 |
| `--json` | 输出包含完整明细的 JSON，而不是文本表格 |

---

**文档导航**：[文档首页](../README.md) · [入门指南](../getting-started/README.md) · [定制开发](README.md) · [深入参考](../reference/README.md) · [专题研究](../topics/README.md) · [工程历史](../history/README.md)
