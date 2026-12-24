# rve_demo

独立运行的 RV1106 RKIVE/RVE 算子 smoke test 与 demo（不随默认固件打包）。

覆盖 UVC 主链路之外的小图算子：DMA、Filter 5x5、Thresh、Dilate/Erode 5x5、
Map LUT、OrdStat 3x3（min/median/max）、LBP、Integral、EqualizeHist、CSC、
Canny、MagAndAng、SAD 8x8、And/Or/Xor、Add、Sub ABS、8BitTo8Bit、NCC、CCL。
默认使用 320×180 确定性测试图并尽量与 CPU 结果逐像素核对，同时打印 PASS/FAIL
和单次耗时。

## 构建与部署

`rve_demo` 属于独立应用，通过 `app.sh` 显式指定 `RK_APP_TYPE` 构建/部署：

```bash
export BOARD_PASSWORD=luckfox
RK_APP_TYPE=RVE_DEMO ./project/scripts/debug/app.sh rve_demo build
RK_APP_TYPE=RVE_DEMO ./project/scripts/debug/app.sh rve_demo deploy
```

板端运行（已设置 `/oem/usr/lib` rpath，直接执行即可；与正在运行的 `S99uvc` 共存）：

```bash
ssh root@172.32.0.93 /oem/usr/bin/rve_demo
```

若手工执行时仍提示找不到库：

```bash
LD_LIBRARY_PATH=/oem/usr/lib:/oem/lib:/usr/lib:/lib /oem/usr/bin/rve_demo
```

## 注意

- 本 demo 在 CPU 填写/读取 MMZ/CMA 图像前后调用
  `RK_MPI_SYS_MmzFlushCache(blk, RK_FALSE/RK_TRUE)`；漏掉 cache 同步会出现部分行
  读到 0、DMA/积分图等“假失败”。
- 当前 `librve.so` 的 `OrdStatFilter` raw `enMode` 实测为 `0=min, 1=median, 2=max`
  （3×3 窗），与 `rk_ive.h` 的枚举名称顺序不一致；demo 按实测映射并以 CPU 3×3
  参考结果校验。
- CSC 输出 `U8C3_PACKAGE` 需要同时设置 `au64VirAddr[1/2]` 与 `au32Stride[1/2]`
  （见 SDK 的 `sample_comm_rve.c`）；`IVE_CSC_MODE_LIMIT_*` 输出 RGB 限幅
  `[16,235]`，`FULL_*` 把 YUV 16..235 扩展到 RGB `[0,255]`。
- 完整实测记录与限制见
  [RKIVE / RVE 调研与实测](../../../docs/topics/ive-rve.md)。
