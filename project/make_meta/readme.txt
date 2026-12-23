project/make_meta 使用说明
==========================

1. 与 SDK 构建系统集成

带 meta 分区的目标（如 fastboot / 电池 IPC）由顶层流程自动构建 meta：

  # 在已配置的 target 上生成 meta.img 并放入板级 image 目录
  ./build.sh --board BoardConfig-pro-max-nand-fastboot.mk meta
  ./build.sh --board BoardConfig-pro-max-nand-fastboot.mk firmware

触发条件：分区表中存在 meta 分区（解析得到 RK_META_SIZE）或 BoardConfig/solution
显式设置 RK_META_SIZE；RK_META_PARAM、RK_TINY_META、RK_CAMERA_SENSOR_IQFILES 等
由 BoardConfig/solution 提供。输出到
output/boards/<board-id>/image/meta.img，同时把 make_meta_host 复制到 PC tools 目录。

2. 独立使用 build_meta.sh

清除编译文件：
  ./build_meta.sh -c
  ./build_meta.sh --clean

编译指定主摄/副摄 IQ 的 meta.img：
  ./build_meta.sh --main_sensor_iq sensor_iqfile_bin/sc230ai_CMK-OT2115-PC1_30IRC-F16.bin
  ./build_meta.sh --main_sensor_iq sensor_iqfile_bin/sc3338_FKO1_30IRC-F16.bin \
      --second_sensor_iq sensor_iqfile_bin/sc230ai_CMK-OT2115-PC1_30IRC-F16.bin

  --output <image_dir> --rootfs_dir <stage/rootfs> --media_dir <work/media> \
  --pc_tools_dir <work/sysdrv/bin/pc> --boot_medium <emmc|spi_nand> \
  --tiny_meta <y|n> --cam_iqfile "<IQ files>" --meta_param "<params>"

注意：sensor_iqfile_bin/ 下的 IQ 文件需要单独更新；新 sensor 需要同时在
sensor_ae_awb_table/、sensor_init/ 和 build_meta.sh 的 support_sensors 列表中加入。

3. 板端命令（make_meta / make_meta_host）

make_meta_host 运行在主机端，make_meta 运行在板端；make_meta -h 查看完整选项。

板端更新 init_sensor.bin / ae_awb_table.bin / sensor IQ：
  make_meta --update --meta_path /path-to-meta --sensor_init ./init_sensor.bin
  make_meta --update --meta_path /path-to-meta --ae_awb_tab ./ae_awb_table.bin
  make_meta --update --meta_path /path-to-meta \
      --sensor_iq_bin ./sc230ai_CMK-OT2115-PC1_30IRC-F16.bin
  make_meta --update --meta_path /path-to-meta \
      --sensor_iq_bin ./sc230ai_CMK-OT2115-PC1_30IRC-F16.bin \
      --secondary_sensor_iq_bin ./sc3338_FKO1_30IRC-F16.bin

也可以同时更新并修改其他参数：
  make_meta --update --meta_path /path-to-meta \
      --sensor_init ./init_sensor.bin --ae_awb_tab ./ae_awb_table.bin \
      --sensor_iq_bin ./sc230ai_CMK-OT2115-PC1_30IRC-F16.bin --rk_led_value 23

dump / 恢复 meta 分区（IQ bin 不支持恢复）：
  make_meta -d /path-to-meta
  make_meta -r /path-to-meta

注意：
- /path-to-meta 是板端 meta 分区设备节点；可用 `cat /proc/cmdline` 或
  `ls -l /dev/block/by-name/` 确认。例如 SPI NOR 常见为 /dev/mtdblock4，eMMC 为
  /dev/mmcblk0p5；SPI NAND 使用对应 UBI/MTD 分区。
- 双摄方案需要相应增大 meta 分区（常见建议 704KB，具体以分区表为准）。
