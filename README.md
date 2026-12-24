# OnePlus 13 (PJZ110) `memcomp` Kernel Port (6.6.89, Single `boot` AnyKernel3)

Backport of upstream [`nakixii/memcomp`](https://github.com/nakixii/memcomp) (`v1-0002` + `v1-0003`) to OnePlus 13 (SM8750 / PJZ110) stock Android 16 / ColorOS 16.0.7.201(CN01) kernel (`6.6.89-android15-8-o-g5a5534458764-4k`).

## Repository Layout
```text
.
├── README.md
├── NOTES.md                                  # Step-by-step & cross-device porting guide
├── anykernel3/
│   └── anykernel.sh                          # Single-boot AnyKernel3 config (split_boot/flash_boot)
├── configs/
│   └── memcomp_lz4.fragment                  # Config fragment (MEMCOMP=y, lz4, CRYPTO_LZ4=y)
├── patches/
│   ├── 0001-memcomp-v1-0002-add-SWP_MEMCOMP-swap-entry-type.patch
│   ├── 0002-memcomp-v1-0003-backport-core-in-memory-compression-.patch
│   ├── 0003-memcomp-isolate-private-zsmalloc-and-silently-skip-5.patch
│   └── 0004-memcomp-fix-6.6.89-build-can_split_folio-register_sh.patch
├── releases/
│   ├── OP13-PJZ110-memcomp-lz4-learn.zip     # Flashable single-boot AnyKernel3 zip (18M)
│   └── OP13-PJZ110-memcomp-lz4-learn.zip.sha256
└── scripts/
    └── build.sh                              # Build, KMI symbol check, and zip packaging script
```

## Key Features
- **Exact KMI match**: Built on `OnePlusOSS/android_kernel_common_oneplus_sm8750` commit `5a5534458` (`6.6.89`, `clang-r510928` / `18.0.0`).
- **Isolated private `zsmalloc` (`mm/memcomp_zsmalloc.c`)**:
  - `mc_*` symbol prefix, zero `EXPORT_SYMBOL_GPL` exports.
  - Dynamic CPU hotplug state (`CPUHP_AP_ONLINE_DYN`) and renamed slab caches (`mc_zs_handle` / `mc_zspage`).
  - Leaves `CONFIG_ZSMALLOC=m` and `CONFIG_ZRAM=m` untouched (`__crc_` count: `16282` vs `16282`, 0 diffs).
- **Single-`boot` conflict mitigation**:
  - Silently skips the 5 conflicting stock modules in `kernel/module/main.c` (`zram`, `zsmalloc`, `oplus_bsp_hybridswap_zram`, `oplus_bsp_zram_opt`, `oplus_bsp_zsmalloc`) without modifying `system_dlkm` or `vendor_dlkm`.
- **Default compressor**: `lz4` (`CONFIG_MEMCOMP_DEFAULT_COMPRESSOR="lz4"`, `CONFIG_CRYPTO_LZ4=y` built-in).
- **Verified on**:
  - ARM64 QEMU (`memcomp: using lz4`, clean boot).
  - Real device: PJZ110 `PJZ110_16.0.7.201(CN01)`, `init_boot_a` KernelSU LKM preserved.

## Quick Start
1. Apply the patches onto `OnePlusOSS/android_kernel_common_oneplus_sm8750` commit `5a5534458`:
   ```bash
   git checkout -b memcomp-port 5a5534458
   git am /path/to/patches/*.patch
   ```
2. Extract the stock X.509 public key (`pjz110.pem`) from your stock `boot.img` backup (see [NOTES.md](NOTES.md)).
3. Run `scripts/build.sh` to compile, verify KMI symbols, and package the AnyKernel3 zip.
