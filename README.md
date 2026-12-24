# 一加 13（PJZ110）`memcomp` 内核移植（6.6.89 · 单 `boot` AnyKernel3 方案）

将上游 [`nakixii/memcomp`](https://github.com/nakixii/memcomp)（`v1-0002` + `v1-0003`）从 Linux 6.12 回移到一加 13（SM8750 / PJZ110）ColorOS `16.0.7.201(CN01)`（Android 16）原厂内核 **`6.6.89-android15-8-o-g5a5534458764-4k`** 的完整学习与复现仓库。

> 学习笔记与跨机型（如小米 / Redmi / 其他 GKI 机型）通用移植指南见 [NOTES.md](NOTES.md)。

---

## 仓库结构

```text
.
├── README.md
├── NOTES.md                                  # 从 0 移植笔记 & 跨机型通用踩坑速查
├── anykernel3/
│   └── anykernel.sh                          # 单 boot AnyKernel3 配置（split_boot / flash_boot）
├── configs/
│   └── memcomp_lz4.fragment                  # 内核配置片段（MEMCOMP=y、lz4、CRYPTO_LZ4=y）
├── patches/
│   ├── 0001-memcomp-v1-0002-add-SWP_MEMCOMP-swap-entry-type.patch
│   ├── 0002-memcomp-v1-0003-backport-core-in-memory-compression-.patch
│   ├── 0003-memcomp-isolate-private-zsmalloc-and-silently-skip-5.patch
│   └── 0004-memcomp-fix-6.6.89-build-can_split_folio-register_sh.patch
├── releases/
│   ├── OP13-PJZ110-memcomp-lz4-learn.zip     # 已编译验证的单 boot 刷机包（18M）
│   └── OP13-PJZ110-memcomp-lz4-learn.zip.sha256
└── scripts/
    └── build.sh                              # 编译、KMI 符号核对与 AnyKernel3 打包脚本
```

---

## 核心特性

- **精确对齐原厂 KMI 与编译器**：基于 `OnePlusOSS/android_kernel_common_oneplus_sm8750` 提交 `5a5534458`（`6.6.89`）及官方配套 `clang-r510928`（Clang `18.0.0`），构建时传入 `LOCALVERSION=""` 去掉 `+` / `-dirty` 后缀。
- **私有 `zsmalloc` 隔离（`mm/memcomp_zsmalloc.c`）**：
  - 所有公开 API 函数增加 `mc_` 前缀，清空全部 `EXPORT_SYMBOL_GPL` 导出，保持零符号泄漏；
  - 使用动态 CPU 热插拔槽位 `CPUHP_AP_ONLINE_DYN` 并重命名 slab 缓存（`mc_zs_handle` / `mc_zspage`）；
  - 保留原厂 `CONFIG_ZSMALLOC=m` 与 `CONFIG_ZRAM=m` 不变，KMI `__crc_` 导出符号与纯净基线完全一致（`16282` vs `16282`，0 差异）。
- **单 `boot` 静默跳过冲突模块**：
  - 不修改 `system_dlkm` / `vendor_dlkm` 只读分区，在 `kernel/module/main.c` 的 `load_module()` 中静默跳过 5 个冲突模块：
    `zram`、`zsmalloc`、`oplus_bsp_hybridswap_zram`、`oplus_bsp_zram_opt`、`oplus_bsp_zsmalloc`。
- **默认压缩算法**：`lz4`（`CONFIG_MEMCOMP_DEFAULT_COMPRESSOR="lz4"`，且 `CONFIG_CRYPTO_LZ4=y` 内建编译）。
- **已通过验证**：
  - ARM64 QEMU 离线启动：`memcomp: using lz4`，无 Oops / Panic。
  - 真机验证：PJZ110 `PJZ110_16.0.7.201(CN01)` 正常开机，完整保留 `init_boot_a` 中的 KernelSU LKM。

---

## 快速复现

1. 基于 `OnePlusOSS/android_kernel_common_oneplus_sm8750` 提交 `5a5534458` 应用本仓库的 4 个补丁：
   ```bash
   git checkout -b memcomp-port 5a5534458
   git am /path/to/patches/*.patch
   ```
2. 从自己手机原厂备份 `boot.img` 中提取 X.509 模块签名验证公钥 `pjz110.pem`（具体脚本与原理见 [NOTES.md](NOTES.md)）。
3. 按需修改路径变量后运行 `scripts/build.sh`，完成编译、KMI 符号核对并生成 AnyKernel3 单 `boot` 刷机包。
4. 刷入前请务必保留原厂 `boot.img` 备份，以便随时通过 `fastboot flash boot boot.img` 救砖恢复。

---

## 真机验收命令

```bash
adb shell "cat /proc/version; echo '---'; su -c 'cat /sys/kernel/mm/memcomp/compressor; echo ---; cat /sys/kernel/mm/memcomp/stat; echo ---; dmesg | grep -i memcomp | head -n 20'"
```

---

## 引用与致谢

感谢以下开源项目与社区参考仓库：

- [`nakixii/memcomp`](https://github.com/nakixii/memcomp) & [`nakixii/linux`](https://github.com/nakixii/linux) — `memcomp` 核心设计与 `series-v1` / `android16-6.12` 上游补丁实现
- [`OnePlusOSS/kernel_manifest`](https://github.com/OnePlusOSS/kernel_manifest) & [`OnePlusOSS/android_kernel_common_oneplus_sm8750`](https://github.com/OnePlusOSS/android_kernel_common_oneplus_sm8750) — 一加 13（SM8750）官方开源内核源码
- [`osm0sis/AnyKernel3`](https://github.com/osm0sis/AnyKernel3) — 单 `boot` 通用内核打包框架
- [`ferstar/kernel_manifest`](https://github.com/ferstar/kernel_manifest) — 一加内核构建参考清单
- [`yingchao6622/Oplus13-sakura-build`](https://github.com/yingchao6622/Oplus13-sakura-build) — 一加 13 内核编译参考
- [`tiann/KernelSU`](https://github.com/tiann/KernelSU) — Android 内核态 Root 方案（`init_boot` LKM）

---

## 声明

本项目仅用于内核学习与技术研究，刷机存在风险，请务必提前备份原厂分区并自行承担操作风险。
