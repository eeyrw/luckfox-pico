![luckfox](https://github.com/LuckfoxTECH/luckfox-pico/assets/144299491/cec5c4a5-22b9-4a9a-abb1-704b11651e88)
# Luckfox Pico SDK

[中文版](./README_CN.md) | [Development documentation](./docs/README.md)

This repository is a customized SDK for Luckfox Pico (RV1103/RV1106) boards based on
Rockchip's Linux 5.10.160 SDK. The build is organized around layered board/solution
configuration and the standard embedded Linux stages:

```text
config -> U-Boot -> kernel -> kernel modules -> rootfs -> media payload -> firmware/package
```

- Board hardware facts, storage/rootfs profiles, features and finished targets live under
  `project/`.
- Full-stack solutions (`uvc`, `audio_rt`, `fastboot`) live under `project/solutions/`
  and own their kernel patches/config, DTS fragments, Buildroot fragments, rootfs
  overlays, hooks, module loader and optional application source.
- `BoardConfig-*.mk` targets only compose layers; output is isolated per target under
  `output/boards/<board-id>/{config,build,stage,image}`. Top-level `output/{image,out,config,current}`
  are compatibility symlinks to the current target.
- Base firmware contains no auto-started user application. Applications are built and
  deployed independently with `project/scripts/debug/app.sh`.
- The external toolchain is fixed to `arm-rockchip830-linux-uclibcgnueabihf`
  (GCC 8.3 + uClibc); do not switch to a glibc/musl toolchain.

## Quick start

Recommended host: Ubuntu 22.04.

```bash
# Check host tools and print install hints
./build.sh check

# Install/activate the bundled cross toolchain if needed
cd tools/linux/toolchain/arm-rockchip830-linux-uclibcgnueabihf/
source env_install_toolchain.sh

# Select a target interactively (lists the 16 BoardConfig targets)
./build.sh lunch

# Or select a target for one invocation without changing .BoardConfig.mk
./build.sh --board BoardConfig-pro-max-nand-uvc.mk all

# Output: output/boards/pro-max-nand-uvc/image/update.img
./rkflash.sh update
```

The default target is `BoardConfig-pro-max-nand-uvc.mk` (Pico Pro Max / SPI NAND /
Buildroot / UVC solution). Other targets include the plain Buildroot boards,
`pro-max-nand-audio-rt`, `pro-max-nand-fastboot` and `ultra-emmc-fastboot`; see
[docs/config-files-reference.md](docs/config-files-reference.md) for the full list.

## Common build commands

```bash
./build.sh info
./build.sh uboot          # Bootloader stage
./build.sh kernel         # Kernel + DTB + FIT kernel image
./build.sh modules        # Out-of-tree kernel modules (driver = kernel + modules)
./build.sh rootfs         # Buildroot/busybox rootfs + overlays
./build.sh media          # Rockchip media payload (libraries/tools/IQ/AVS data)
./build.sh firmware       # Partition images + update.img from built stages
./build.sh all            # uboot + kernel + modules + rootfs + media + firmware
./build.sh allsave        # all + release/debug archive
./build.sh clean all
```

`firmware` checks stage stamps for `uboot`, `kernel`, `driver`, `rootfs` and `media`
(plus `recovery` when enabled); rebuild the affected stage before repackaging.
`clean <stage>` invalidates the matching stamps; `ensure_pc_tools` keeps board-local
host scripts in sync with `project/scripts`/`sysdrv/tools/pc`. See
[docs/build-system-audit.md](docs/build-system-audit.md) for the full audit and known
limitations. Direct subsystem invocation is also supported after configuration is
generated (`./build.sh config`):

```bash
make -C sysdrv info
make -C media info
```

See [docs/build-flow.md](docs/build-flow.md) for stage inputs/outputs and
[docs/build-and-flash.md](docs/build-and-flash.md) for flashing and incremental rebuilds.

## Applications

UVC (`uvc_tiny` / `rk_mpi_uvc`) and real-time audio (`fluidsynth_rt`) sources live inside
their solutions. Build/deploy them separately:

```bash
export BOARD_PASSWORD=luckfox
./project/scripts/debug/app.sh uvc_tiny build
./project/scripts/debug/app.sh uvc_tiny --host 192.168.10.93 all
```

See [docs/applications.md](docs/applications.md) and
[docs/application-profiles.md](docs/application-profiles.md).

## Documentation

- [Documentation index](docs/README.md)
- [Build and flash](docs/build-and-flash.md)
- [Build flow and output layout](docs/build-flow.md)
- [Build system audit and fixes](docs/build-system-audit.md) (Chinese)
- [Board configuration reference](docs/config-files-reference.md)
- [Porting a new board](docs/porting-new-board.md)
- [Project layout](docs/project-layout.md) / [sysdrv layout](docs/sysdrv-layout.md)
- [Engineering backlog and recent refactors](docs/backlog.md)

## License / notices

This SDK contains Rockchip and third-party vendor components; respect the licenses in the
corresponding source directories. When copying the source tree from Windows, make sure
executable bits and symlinks are preserved.
