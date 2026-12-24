# Android GKI 手机从 0 移植 `memcomp` 内核通用学习笔记

> 适用背景：懂 408 基础（OS 分页/缺页异常/页面置换/链接与符号表）、基础 C 语言、常用 Linux 命令。  
> 核心目标：**不需要背命令**，照着这份手册就能独立把 `memcomp` 移植到任意开源 GKI 内核的手机（一加 / 小米 / Redmi / Pixel 等）。

---

## 一、先用 408 概念搞懂 6 个核心原理

| 内核术语 | 对应 408 / 计算机基础概念 | 一句话大白话 |
| :--- | :--- | :--- |
| **`boot.img` vs `init_boot.img`** | 启动引导分区拆分 | Android 13+（Boot Header v4）把 `ramdisk`（KernelSU 所在位置）挪去了 `init_boot`，**`boot` 里只有纯粹的内核 `Image`**，所以单刷 `boot` 不会丢 Root。 |
| **GKI / KMI** | 主程序 + 动态链接库接口契约 | 手机驱动（`.ko`）在 `system_dlkm` / `vendor_dlkm` 分区，开机动态加载进内核。KMI（如 `android15-6.6`）保证内核和驱动接口匹配。 |
| **`CONFIG_MODVERSIONS` / `__crc_*`** | 链接器符号表 + CRC32 校验 | 内核给每个导出符号算一个 4 字节 CRC32 校验值。加载 `.ko` 时核对 CRC，哪怕函数参数/结构体差 1 bit 都会拒绝加载。 |
| **`pjz110.pem`（X.509 公钥）** | 非对称加密 / 数字签名 | 厂商用私钥给所有原厂 `.ko` 盖章，把对应公钥嵌进原厂 `boot.img`。我们没有私钥，但**把公钥从原厂 `boot.img` 抠出来塞进新内核**，就能认原厂驱动。 |
| **`SWP_MEMCOMP`（`v1-0002`）** | 页表项（PTE）`Present=0` 扩展 | 页面被压缩后，PTE 有效位清零，里面 `type` 填 `SWP_MEMCOMP`（不是硬盘 swap），`offset` 填压缩池里的索引。缺页异常时据此原地解压读回。 |
| **私有 `mc_zsmalloc` + 静默跳过** | 符号命名空间隔离 + 门卫钩子 | 单 `boot` 方案不改只读的 `vendor_dlkm`。为了不跟原厂 `zsmalloc.ko` / `oplus_bsp_zsmalloc.ko` 撞符号，给 `memcomp` 单独编一份 `mc_*` 前缀且**0 导出**的 `zsmalloc`；并在 `load_module()` 里拦截冲突模块直接 `return 0`。 |

---

## 二、`memcomp` 改动的核心内核文件地图

以后移植任何手机、任何版本，只要认得这几个文件就不会迷路：

- **`include/linux/swap.h` / `swapops.h`**：新增 `SWP_MEMCOMP` 页表项类型（`v1-0002`）。
- **`mm/memcomp.c` + `mm/memcomp/*.h`**：`memcomp` 压缩池核心本体（独立目录，最干净）。
- **`mm/memcomp_zsmalloc.c`**（我们加的隔离层）：`mm/zsmalloc.c` 的私有分身，加 `mc_` 前缀、清空 `EXPORT_SYMBOL_GPL`、改用 `CPUHP_AP_ONLINE_DYN`、改 slab 缓存名。
- **`mm/vmscan.c`**：**页面置换（LRU / `kswapd`）**——无 swap 时也允许扫描匿名页，回收时优先走 `memcomp_try`。
- **`mm/memory.c`**：**缺页异常 / 页表销毁**（`zap_pte_range` 里释放 `memcomp` 压缩块防泄漏）。
- **`mm/rmap.c`**：反向映射（`try_to_unmap_one` 里走 `memcomp_entry_get` / `memcomp_invalidate`）。
- **`mm/migrate.c`**：物理页搬家时把 `memcomp` 标记一起搬到新页。
- **`mm/huge_memory.c`**：大页（THP）重映射时取消延迟拆分标记，并把 `can_split_folio` 去掉 `static`。
- **`mm/internal.h`**：`MEMCOMP_INCOMPRESSIBLE` 不可压缩页哈希标记（`xxh64`，避免重复白压视频/图片）。
- **`kernel/module/main.c`**：单 `boot` 门卫函数 `memcomp_should_skip_module()`，开机静默跳过冲突 `.ko`。

---

## 三、通用 6 阶段移植手册（一加 / 小米 / 其他 GKI 机型通用）

### 阶段 1：体检与记录手机基线

1. **必须在 WSL 的 `ext4` 目录里工作**（如 `/home/<user>/...`），**不要**放 `/mnt/d/`（NTFS 不区分大小写会炸源码）。
2. 检查空间与内存（建议磁盘 ≥ 80 GB，内存 8 GB 时编译用 `-j4`～`-j6` 防 OOM）：
   ```bash
   df -h ~
   nproc
   free -h
   ```
3. **先备份原厂 `boot.img` / `init_boot.img` / `vendor_dlkm.img` 等救砖文件**（严禁修改）。
4. 通过 `adb` 记下目标手机的 4 个关键信息：
   ```bash
   # WSL2 默认 USB 在 Windows 侧，直接调 Windows 的 adb.exe 最省事
   ADB="/mnt/d/aaaa/others/ROOTTOOL/platform-tools/adb.exe"
   "$ADB" shell "uname -a; echo '---'; cat /proc/version; echo '---'; getprop ro.build.display.id"
   # 查内存压缩相关冲突模块
   "$ADB" shell "ls /system_dlkm/lib/modules/* /system_dlkm/lib/modules/*/* /vendor_dlkm/lib/modules/* 2>/dev/null | grep -iE 'zram|zsmalloc|hybrid|nandswap|zcomp|mi_|oplus_'"
   "$ADB" shell "lsmod | grep -iE 'zram|zsmalloc|hybrid|nandswap'"
   ```
   **记录下来：**
   - 内核版本 + KMI + Git hash（如 `6.6.89-android15-8-o-g5a5534458764-4k`）
   - Clang 版本（如 `r510928` / `clang 18.0.0`）
   - 冲突模块清单（看被依赖数 refcount 是否为 0）

---

### 阶段 2：拉取并精确锁定开源内核源码

不同厂商的常见开源仓库入口：
- **一加 / OPPO**：`https://github.com/OnePlusOSS/kernel_manifest.git`（用 `repo init -m <机型>.xml`）
- **小米 / Redmi**：`https://github.com/MiCode/Xiaomi_Kernel_OpenSource.git`（通常是单 git 仓，按机型代号分支拉取，如 `fuxi-t-oss`、`dada-u-oss` 等）
  - 小米常见注意点：部分新机只开源了内核树的一部分（或者版本比线上系统略旧/略新），**务必先核对顶层 `Makefile` 的 `VERSION`/`PATCHLEVEL`/`SUBLEVEL` 是否与手机 `uname -r` 一致**；如果 `MiCode` 只有基础树，也可结合 Google ACK（`android.googlesource.com/kernel/common`）按 `android15-6.6-YYYY-MM` 标签对照。
- **只需核心 5 个仓（单 `boot` 无需拉整套 Bazel/Java/Rust）**：
  ```bash
  # 示例：一加 SM8750 Android 16
  repo init -u https://github.com/OnePlusOSS/kernel_manifest.git -b oneplus/sm8750 -m oneplus_13_b.xml --depth=1
  repo sync -c -j4 --no-tags --no-clone-bundle \
    kernel_platform/common \
    kernel_platform/prebuilts/clang/host/linux-x86 \
    kernel_platform/prebuilts/kernel-build-tools \
    kernel_platform/prebuilts/build-tools \
    kernel_platform/tools/mkbootimg
  ```
- **如果 `common` 最新提交比手机版本新**（例如拉到 `6.6.118` 但手机是 `6.6.89`）：
  ```bash
  git -C kernel_platform/common fetch --depth=20 origin <分支名>
  git -C kernel_platform/common log --oneline -n 20
  # 找到与 uname -r 中 g<hash> 或系统版本匹配的 commit，建基线分支
  git -C kernel_platform/common checkout -b memcomp-base <COMMIT_HASH>
  head -n 5 kernel_platform/common/Makefile
  ```

---

### 阶段 3：提取原厂公钥 + 编通纯净基线 4K `Image`

1. 拆解原厂 `boot.img`（只读备份！）：
   ```bash
   python3 .../tools/mkbootimg/unpack_bootimg.py --boot_img <原厂boot.img> --out stock-boot
   file stock-boot/kernel
   ```
   - 确认是 `ARM64 boot executable Image, little-endian, 4K pages`（若是 `gzip`/`lz4` 压缩的要先解压再扫证书）。
2. 提取内置 X.509 公钥：扫描二进制中 `0x30 0x82` 开头并交给 `openssl x509 -inform DER -outform PEM` 校验导出为 `keys/<device>.pem`（脚本见本项目 `keys/extract_certs.py`）。
3. 生成纯净基线 `.config` 并编译 `Image`（用 `O=out-baseline` 保持源码目录干净）：
   ```bash
   export KSRC=<内核源码路径>
   export CLANG_BIN=<clang-rXXXXXX/bin路径>
   export OUT=<工作目录>/out-baseline

   mkdir -p "$OUT"
   PATH="$CLANG_BIN:$PATH" make -C "$KSRC" O="$OUT" ARCH=arm64 LLVM=1 LLVM_IAS=1 gki_defconfig

   "$KSRC/scripts/config" --file "$OUT/.config" \
     --set-str SYSTEM_TRUSTED_KEYS "<工作目录>/keys/<device>.pem" \
     --set-str LOCALVERSION "-android15-8-o-g<hash>-4k"

   PATH="$CLANG_BIN:$PATH" make -C "$KSRC" O="$OUT" ARCH=arm64 LLVM=1 LLVM_IAS=1 olddefconfig
   # 记得检查 LTO：grep CONFIG_LTO "$OUT/.config"（8GB 内存注意 FULL 可能 OOM）
   PATH="$CLANG_BIN:$PATH" make -C "$KSRC" O="$OUT" ARCH=arm64 LLVM=1 LLVM_IAS=1 \
     LOCALVERSION="" -j6 Image
   ```
   - 对比 `stock-boot/kernel` 与 `out-baseline/arch/arm64/boot/Image` 的大小与 `file` 输出。

---

### 阶段 4：回移 `memcomp` + 隔离 + 单 `boot` 门卫

1. 从基线开新分支：`git checkout -b memcomp-port memcomp-base`
2. 拉取上游补丁：`git clone --depth=1 https://github.com/nakixii/memcomp.git`
3. 打 `v1-0002`（`SWP_MEMCOMP` PTE 类型）：
   ```bash
   git apply --exclude=MAINTAINERS .../v1-0002-*.patch
   git add -A && git commit -m "memcomp: v1-0002 add SWP_MEMCOMP swap entry type"
   ```
4. 打 `v1-0003`（核心本体，用 `--reject` 把冲突生成 `.rej` 小抄逐个回移）：
   ```bash
   git apply --exclude=MAINTAINERS --exclude='Documentation/*' --reject .../v1-0003-*.patch
   find . -name '*.rej' | sort
   ```
   - 逐个解决 `.rej`（删掉 `.rej` 后 `git commit` 存档）。
5. **私有 `zsmalloc` 隔离**（当目标手机 `CONFIG_ZSMALLOC=m` 或有厂商 `zsmalloc` 模块时）：
   - 复制 `mm/zsmalloc.c` → `mm/memcomp_zsmalloc.c`：
     - 删除全部 `EXPORT_SYMBOL_GPL(...)` 和 `MODULE_*`
     - 将 11 个 API 函数加 `mc_` 前缀（**注意别误改结构体名 `struct zs_pool_stats`！**）
     - 改 slab 缓存名 `"zs_handle"` → `"mc_zs_handle"`、`"zspage"` → `"mc_zspage"`
     - 改用 `CPUHP_AP_ONLINE_DYN`，并把判断改为 **`if (ret < 0)`**
     - 用 `subsys_initcall(mc_zs_init);`，注释/移除 `zpool_register_driver` 和 `zs_stat_init/exit`（加 `__maybe_unused` 防 `-Werror`）
     - 补一行 `void mc_zs_destroy_pool(struct zs_pool *pool);` 前向声明
   - `mm/Makefile`：`obj-$(CONFIG_MEMCOMP) += memcomp.o memcomp_zsmalloc.o`
   - `mm/memcomp.c` 顶部 `#include` 之前加 `#define zs_create_pool mc_zs_create_pool` 等 8 个宏映射
   - `mm/Kconfig`：去掉 `ZRAM=n` 和 `select ZSMALLOC`（保持原厂 `ZRAM=m`、`ZSMALLOC=m`！）
6. **单 `boot` 静默跳过冲突模块**：
   - 在 `kernel/module/main.c` 的 `load_module()` 中、`layout_and_allocate()` 成功后、`add_unformed_module()` 之前加门卫：
     - 匹配到目标机型的冲突模块名（如一加的 `zram`, `zsmalloc`, `oplus_bsp_hybridswap_zram`, `oplus_bsp_zram_opt`, `oplus_bsp_zsmalloc`；**小米机型换成它自己的 ZRAM / mi_zram / zsmalloc 等模块名**）
     - 打印 `pr_info("memcomp: silently skipping conflicting module %s\n", mod->name);` 后 `err = 0; goto free_module;`

---

### 阶段 5：配置压缩算法、编译、KMI 核对与 QEMU 验证

1. 复制基线 `.config` 到 `out-memcomp/.config`，打开 `MEMCOMP` 与喜欢的压缩后端（如 `lz4` 或 `zstd`）：
   ```bash
   "$KSRC/scripts/config" --file "$OUT/.config" \
     -e MEMCOMP \
     --set-str MEMCOMP_DEFAULT_COMPRESSOR "lz4" \
     -e CRYPTO_LZ4 \
     -e CRYPTO_ZSTD \
     -d ZSWAP \
     -d LOCALVERSION_AUTO
   PATH="$CLANG_BIN:$PATH" make -C "$KSRC" O="$OUT" ARCH=arm64 LLVM=1 LLVM_IAS=1 olddefconfig
   ```
2. 编译（**务必传 `LOCALVERSION=""` 去掉尾巴上的 `+` 号！**）：
   ```bash
   PATH="$CLANG_BIN:$PATH" make -C "$KSRC" O="$OUT" ARCH=arm64 LLVM=1 LLVM_IAS=1 \
     LOCALVERSION="" \
     KBUILD_BUILD_USER="weytime" KBUILD_BUILD_HOST="op13-memcomp" \
     -j6 Image
   ```
   - 遇到报错用 `... 2>&1 | grep -E 'error:|fatal error:' | head -n 40` 精准抓错。
3. **KMI 符号核对（必做！）**：
   ```bash
   NM="$CLANG_BIN/llvm-nm"
   # 1) __crc_ 数量一致
   "$NM" out-baseline/vmlinux | grep ' __crc_' | wc -l
   "$NM" out-memcomp/vmlinux  | grep ' __crc_' | wc -l
   # 2) __crc_ 名字 diff 应为空
   diff <("$NM" out-baseline/vmlinux | awk '/ __crc_/ {print $3}' | sort) \
        <("$NM" out-memcomp/vmlinux  | awk '/ __crc_/ {print $3}' | sort) | head
   # 3) 私有 zsmalloc 零导出
   "$NM" out-memcomp/vmlinux | grep -E ' __crc_zs_' || echo "[OK] zero __crc_zs_*"
   # 4) 核对 uname -r（必须无 '+'、无 '-dirty'）
   strings out-memcomp/arch/arm64/boot/Image | grep 'Linux version 6.6'
   ```
4. **ARM64 QEMU 离线试启动（零风险验证 `memcomp: using lz4`）**：
   ```bash
   timeout 10 qemu-system-aarch64 \
     -M virt -cpu cortex-a57 -smp 2 -m 512M -nic none -no-reboot \
     -kernel out-memcomp/arch/arm64/boot/Image \
     -nographic \
     -append "console=ttyAMA0 loglevel=7" \
     | grep -iE 'Linux version|memcomp|lz4|panic|oops'
   ```
   看到 **`memcomp: using lz4`** 且无 Oops/Panic 就稳了！

---

### 阶段 6：AnyKernel3 打包与真机验收

1. 拉取 `https://github.com/osm0sis/AnyKernel3.git`，修改 `anykernel.sh`：
   - `do.devicecheck=0`
   - `BLOCK=/dev/block/by-name/boot;`
   - `IS_SLOT_DEVICE=1;`
   - 用 **`split_boot;`** + **`flash_boot;`**（跳过 ramdisk 解包/重打包，保护 `init_boot` 的 KernelSU）
2. 复制 `Image` 并打包（排除 `.git`），推送到手机 `/sdcard/Download/`，用 KernelSU / FKM / HKF 刷入。
3. 开机验收（注意 `/sys/kernel/mm/memcomp/*` 需要 `su -c`）：
   ```bash
   "$ADB" shell "cat /proc/version; echo '---'; su -c 'cat /sys/kernel/mm/memcomp/compressor; echo ---; cat /sys/kernel/mm/memcomp/stat; echo ---; dmesg | grep -i memcomp | head -n 20'"
   ```

---

## 四、跨版本 / 跨品牌高频踩坑速查表

| 现象 / 报错 | 原因 | 解法 |
| :--- | :--- | :--- |
| `can_split_folio` undeclared | 6.6 里它在 `mm/huge_memory.c` 是 `static` | 去掉 `static`，在 `mm/internal.h` 补声明 |
| `shrinker_alloc` / `shrinker_register` undeclared | 6.7+ 才引入的新 API | 6.6 改用静态 `struct shrinker` + `register_shrinker(&obj, "name")` |
| `folio_clear_partially_mapped` / `MTHP_STAT_NR_ANON_PARTIALLY_MAPPED` 不存在 | 6.6 接口不同 | 改用 `__folio_clear_partially_mapped(folio)`，删掉不存在的 stat |
| `__migrate_folio` 找不到 | 6.6 里函数名叫 `migrate_folio_extra` | 在 `migrate_folio_extra()` 里挂钩 `memcomp_migrate_folio()` |
| `pageout(folio, mapping, &plug, folio_list)` 参数太多 | 6.6 的 `pageout()` 只有 3 个参数 | 去掉第 4 个参数 `folio_list` |
| `uname -r` 尾巴多了 `-gxxxx-dirty` | `CONFIG_LOCALVERSION_AUTO=y` | 关掉 `-d LOCALVERSION_AUTO` |
| `uname -r` 尾巴多了 `+` | 6.6 `scripts/setlocalversion` 不再看 `.scmversion` | `make` 时显式传 **`LOCALVERSION=""`**，并删 `include/config/kernel.release` |
| `qemu` 报 `failed to find romfile "efi-virtio.rom"` | 默认建了虚拟网卡 | 加 `-nic none` |
| `memcomp` 跑 `adb cat` 报 `Permission denied` | SELinux / root 权限 | 用 `su -c 'cat /sys/kernel/mm/memcomp/stat'` |
| `CONFIG_MEMCOMP` 选了 `lz4` 但没生效 | `CRYPTO_LZ4` 是 `=m` 而不是 `=y` | 务必 `-e CRYPTO_LZ4`（编进内核本体） |
| 换小米手机时 `.config` 找不到 `gki_defconfig` | 部分小米仓使用独立 defconfig 或合并配置 | 先查 `arch/arm64/configs/`；若要对齐小米官方，看 `README` 里的构建命令与 clang 版本 |

---

## 五、本次一加 13（PJZ110 / `6.6.89`）关键路径与救砖备忘

- 主工作目录：`/home/weytime/op13-memcomp-learn/`
- 内核源码（分支 `memcomp-base` = `5a5534458`，分支 `memcomp-port` = 我们的移植）：
  `/home/weytime/op13-memcomp-learn/kernel-src/kernel_platform/common`
- 提取的原厂模块验证公钥：`/home/weytime/op13-memcomp-learn/keys/pjz110.pem`
- 基线构建输出：`/home/weytime/op13-memcomp-learn/out-baseline/`
- memcomp 构建输出：`/home/weytime/op13-memcomp-learn/out-memcomp/`
- 上游参考仓库：`/home/weytime/op13-memcomp-learn/refs/memcomp/`（中文原理解读在 `whitepaper/memcomp-post.zh.md`）
- 最终刷机包：`/home/weytime/op13-memcomp-learn/OP13-PJZ110-memcomp-lz4-learn.zip`
- 只读救砖备份：`/mnt/d/aaaa/ai/Oneplus/Backup/`

**10 秒救砖命令（万一刷错开不了机，进 fastboot 后执行）：**
```bash
/mnt/d/aaaa/others/ROOTTOOL/platform-tools/fastboot.exe flash boot /mnt/d/aaaa/ai/Oneplus/Backup/boot.img
/mnt/d/aaaa/others/ROOTTOOL/platform-tools/fastboot.exe reboot
```
