![luckfox](https://github.com/LuckfoxTECH/luckfox-pico/assets/144299491/cec5c4a5-22b9-4a9a-abb1-704b11651e88)
# Luckfox Pico SDK

[中文版](./README_CN.md) | [Documentation](./docs/README.md)

This repository is a customized SDK for Luckfox Pico (RV1103/RV1106) boards based on
Rockchip Linux 5.10.160. If you are new to embedded Linux, start with
[Basic concepts](docs/getting-started/concepts.md) (Chinese) and the
[Getting started guide](docs/getting-started/README.md), then follow the quick start below.

## Quick start (default: Pro Max / SPI NAND / Buildroot / UVC)

Recommended host: Ubuntu 22.04. Keep the source tree on a Linux filesystem (do not build from
a Windows-mounted directory).

```bash
# 1. Check host tools and install hints
./build.sh check

# 2. Install/activate the fixed external GCC 8.3 + uClibc toolchain if needed
cd tools/linux/toolchain/arm-rockchip830-linux-uclibcgnueabihf/
source env_install_toolchain.sh
cd - >/dev/null

# 3. Select a target (lists 16 BoardConfig targets)
./build.sh lunch
# Or select a target for one invocation without changing .BoardConfig.mk
./build.sh --board BoardConfig-pro-max-nand-uvc.mk info

# 4. First full build
./build.sh --board BoardConfig-pro-max-nand-uvc.mk all

# 5. Flash the complete image
./rkflash.sh update
```

The output is `output/boards/pro-max-nand-uvc/image/update.img`; `output/image` is a
compatibility symlink to the current target. See
[Build and flash](docs/getting-started/build-and-flash.md) for Loader entry, single-partition
flashing and incremental rebuild guidance.

Default UVC board access: root password `luckfox`; USB CDC-NCM `172.32.0.93` (host side usually
`172.32.0.50`); eth0 `192.168.10.93/24`. After flashing, verify the final DTB/config using
[Inspect final DT and configuration](docs/getting-started/inspect-build-output.md).

## Repository model

```text
project/ (board configs and solutions) + sysdrv/ (boot/kernel/rootfs) + media/ (Rockchip media)
        │
        ▼
build stages: uboot → kernel → modules → rootfs → media → firmware
        │
        ▼
output/boards/<board-id>/{config,build,stage,image}/
```

- `project/boards/`, `project/profiles/`, `project/targets/`: layered board configuration;
- `project/solutions/`: full product solutions (`uvc`, `audio_rt`, `fastboot`) that own kernel
  patches/config, DTS, Buildroot/rootfs config, module loading, hooks and app sources;
- `sysdrv/`: U-Boot, Linux kernel, drivers, Buildroot/legacy rootfs and build orchestration;
- `media/`: Rockchip media libraries, samples and IQ/AVS resources;
- `output/boards/<board-id>/`: isolated output per target;
- The base BSP rootfs contains no user applications. The **UVC solution** (`pro-max-nand-uvc`)
  packages `rk_mpi_uvc` into `/oem` and auto-starts it from `/etc/init.d/S99uvc`; other apps
  and iterative development use `project/scripts/debug/app.sh`.

## Common commands

```bash
./build.sh info          # show effective target summary
./build.sh config        # refresh config snapshot only
./build.sh uboot         # U-Boot
./build.sh kernel        # kernel + DTB + boot.img
./build.sh modules       # kernel modules / out-of-tree drivers
./build.sh rootfs        # Buildroot/busybox rootfs + overlays
./build.sh media         # Rockchip media payload
./build.sh firmware      # validate stage stamps and package images
./build.sh all           # full pipeline
./build.sh clean <stage> # clean one stage (clean all is destructive)
```

`firmware` checks stage stamps for `uboot`, `kernel`, `driver`, `rootfs`, `media` (plus
`recovery` when enabled); rebuild the affected stage before packaging. See
[Build flow](docs/reference/build-flow.md) (Chinese) for details.

## Applications

The default `pro-max-nand-uvc` firmware already includes and auto-starts `rk_mpi_uvc`
(log at `/tmp/app.log`). For iterative development/redeploy:

```bash
export BOARD_PASSWORD=luckfox
./project/scripts/debug/app.sh uvc_tiny build
./project/scripts/debug/app.sh uvc_tiny --host 192.168.10.93 stop
./project/scripts/debug/app.sh uvc_tiny --host 192.168.10.93 deploy
./project/scripts/debug/app.sh uvc_tiny --host 192.168.10.93 run
```

On-board service control: `/etc/init.d/S99uvc status|restart|stop|start`.

See [Applications](docs/customization/applications.md) and
[Solutions](docs/customization/solutions.md) (Chinese).

## Documentation

The main documentation is currently written in Chinese, starting at
[docs/README.md](docs/README.md).

- **Getting started**: [Getting started](docs/getting-started/README.md) ·
  [Concepts](docs/getting-started/concepts.md) ·
  [Build and flash](docs/getting-started/build-and-flash.md) ·
  [Inspect final DTB/config](docs/getting-started/inspect-build-output.md) ·
  [Debug/update online](docs/getting-started/debug-update.md)
- **Customization**: [Configuration](docs/customization/configuration.md) ·
  [Kernel config](docs/customization/kernel-config.md) ·
  [Device tree](docs/customization/device-tree.md) ·
  [Buildroot config](docs/customization/buildroot-config.md) ·
  [Applications](docs/customization/applications.md) ·
  [Solutions](docs/customization/solutions.md) ·
  [Porting a board](docs/customization/porting-new-board.md)
- **Reference**: [Troubleshooting](docs/reference/troubleshooting.md) ·
  [Build flow](docs/reference/build-flow.md) ·
  [project/ layout](docs/reference/project-layout.md) ·
  [sysdrv/ layout](docs/reference/sysdrv-layout.md)
- **Topics & history**: [Topics](docs/topics/README.md) · [History](docs/history/README.md)

## Important constraints

- Do not edit the vendor baselines under `sysdrv/source/{kernel,uboot,buildroot}`; put source
  changes in `project/patches/` or `project/solutions/`.
- The external `arm-rockchip830-linux-uclibcgnueabihf` (GCC 8.3 + uClibc) toolchain is fixed;
  do not switch to glibc/musl.
- Build output is isolated per target under `output/boards/<board-id>/`.
- `./build.sh clean all` deletes `.BoardConfig.mk` and the whole `output/` directory.
- This SDK contains Rockchip and third-party components; follow the licenses in each source
  directory. Preserve executable bits and symlinks when copying from Windows.
