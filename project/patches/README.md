# project/patches

集中维护第三方/板级构建 patch：

```text
patches/
├── linux/<version>/        # 规划：kernel 项目改动
├── uboot/<version>/        # 规划：U-Boot 项目改动
├── buildroot/<version>/    # 规划：Buildroot 全局 patch
└── packages/<pkg>/<ver>/   # sysdrv 板级包/工具 patch（当前已迁移部分）
```

当前已迁移：

- `packages/android-tools/4.2.2/`
- `packages/eudev/3.2.7/`
- `packages/kmod/29/`
- `packages/util-linux/2.37.2/`
- `packages/openssl/1.1.1h/`
- `packages/busybox/1.27.2/`

构建时统一复制到工作区对应源码目录后应用，不修改 `sysdrv/source` vendor 树。
