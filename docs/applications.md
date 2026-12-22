# `project/app/` 用户态应用说明

当前目标板（RV1106 Pico Pro Max / SPI NAND / Buildroot）按普通 SBC 使用：
板级构建只关注板子本身，默认固件不包含应用，也不注册默认启动 daemon。

`project/app/` 只保留按需单独实验的应用包：

```text
project/app/
├── Makefile.param        # 应用包公共工具链/媒体库路径配置
├── uvc_app_tiny/         # 当前使用的 UVC 摄像头应用（独立构建/部署）
└── archive/              # 不再用于当前 SBC 板级流程的旧应用，仅作参考
    ├── component/
    ├── fastboot_client/
    ├── ipcweb/
    ├── rkipc/
    ├── rk_smart_door/
    └── wifi_app/
```

> 旧应用源码保留在 `project/app/archive/` 便于查阅，但已移出默认应用目录；
> `app.sh` 只直接支持 `uvc_tiny` 或显式指定 `RK_APP_TYPE` 的普通应用目录。

## 1. 构建与部署方式

板级 `./build.sh` 不再提供 `app` 目标，`all` 只构建 `sysdrv + media + firmware`；
应用不会进入 rootfs/oem/userdata 镜像。

单个应用通过 `project/scripts/debug/app.sh` 编译、部署到板端 `/oem/usr` 并手动运行：

```bash
export BOARD_PASSWORD=luckfox
# 板端 eth0 默认 192.168.10.93；若用默认 --host 则需 USB CDC-NCM 已启用
./project/scripts/debug/app.sh uvc_tiny build
./project/scripts/debug/app.sh uvc_tiny --host 192.168.10.93 deploy
./project/scripts/debug/app.sh uvc_tiny --host 192.168.10.93 run
./project/scripts/debug/app.sh uvc_tiny --host 192.168.10.93 status
./project/scripts/debug/app.sh uvc_tiny --host 192.168.10.93 stop

也可以直接调用应用包：

```bash
make -C project/app/uvc_app_tiny RK_APP_TYPE=UVC_TINY \
  RK_APP_OUTPUT=$PWD/output/out/apps/uvc_app_tiny
```

应用编译依赖板级 media 输出，首次使用前先完成一次板级媒体构建：

```bash
./build.sh --board BoardConfig-SPI_NAND-Buildroot-RV1106_Luckfox_Pico_Pro_Max-IPC.mk media
```

构建产物位于 `output/out/apps/<app>/`，由 `app.sh` rsync 到板端 `/oem/usr/{bin,lib,share,etc}`；
应用启动脚本在 `/oem/usr/bin/RkLunch.sh`，日志在板端 `/tmp/app.log`。
详细 UVC 试跑说明见 [uvc-app.md](uvc-app.md)。

## 2. 当前应用包

### `uvc_app_tiny/`

- `RK_APP_TYPE=UVC_TINY`，RV1106 下构建 `rk_mpi_uvc`；
- 输入 `uvc_mpi_cfg.conf`、`rkuvc.ini`，通过 UVC + CDC-NCM USB 复合设备输出；
- UVC 格式为 MJPEG/H264/H265，分辨率 480p/720p/1080p@30fps；
- 支持固件内基础系统不含 app，按需通过 `app.sh` 构建、部署和启停。

## 3. 已归档应用

`rkipc/`、`ipcweb/`、`rk_smart_door/`、`wifi_app/`、`fastboot_client/` 及
`component/` 位于 `project/app/archive/`，不再随板级配置默认构建，也不再被
`BoardConfig` 的 `RK_APP_TYPE`/模型变量特化。需要参考时可单独进入对应目录按原
Makefile 实验性构建，不保证与当前 SBC 板级配置一致。
