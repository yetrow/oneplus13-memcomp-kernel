#!/usr/bin/env bash
set -euo pipefail

# Example paths (adjust to your own workspace)
WORKDIR="${WORKDIR:-$HOME/op13-memcomp-learn}"
KSRC="${KSRC:-$WORKDIR/kernel-src/kernel_platform/common}"
CLANG_BIN="${CLANG_BIN:-$WORKDIR/kernel-src/kernel_platform/prebuilts/clang/host/linux-x86/clang-r510928/bin}"
KEY_PEM="${KEY_PEM:-$WORKDIR/keys/pjz110.pem}"
OUT_BASE="${OUT_BASE:-$WORKDIR/out-baseline}"
OUT_MEM="${OUT_MEM:-$WORKDIR/out-memcomp}"
AK3_DIR="${AK3_DIR:-$WORKDIR/ak3/AnyKernel3}"
OUT_ZIP="${OUT_ZIP:-$WORKDIR/OP13-PJZ110-memcomp-lz4-learn.zip}"
JOBS="${JOBS:-6}"

if [[ ! -f "$KEY_PEM" ]]; then
  echo "ERROR: Missing stock public key certificate at $KEY_PEM" >&2
  exit 1
fi

mkdir -p "$OUT_MEM"
cp "$OUT_BASE/.config" "$OUT_MEM/.config"

"$KSRC/scripts/config" --file "$OUT_MEM/.config" \
  --set-str SYSTEM_TRUSTED_KEYS "$KEY_PEM" \
  --set-str LOCALVERSION "-android15-8-o-g5a5534458764-4k" \
  -d LOCALVERSION_AUTO \
  -e MEMCOMP \
  --set-str MEMCOMP_DEFAULT_COMPRESSOR "lz4" \
  -e CRYPTO_LZ4 \
  -e CRYPTO_ZSTD \
  -d ZSWAP

PATH="$CLANG_BIN:$PATH" make -C "$KSRC" O="$OUT_MEM" ARCH=arm64 LLVM=1 LLVM_IAS=1 olddefconfig
PATH="$CLANG_BIN:$PATH" make -C "$KSRC" O="$OUT_MEM" ARCH=arm64 LLVM=1 LLVM_IAS=1 \
  LOCALVERSION="" \
  KBUILD_BUILD_USER="${KBUILD_BUILD_USER:-weytime}" \
  KBUILD_BUILD_HOST="${KBUILD_BUILD_HOST:-op13-memcomp}" \
  -j"$JOBS" Image

echo "=== KMI Symbol Check ==="
NM="$CLANG_BIN/llvm-nm"
BASE_CNT="$("$NM" "$OUT_BASE/vmlinux" | grep -c ' __crc_')"
MEM_CNT="$("$NM" "$OUT_MEM/vmlinux" | grep -c ' __crc_')"
echo "baseline __crc_: $BASE_CNT"
echo "memcomp  __crc_: $MEM_CNT"
diff <("$NM" "$OUT_BASE/vmlinux" | awk '/ __crc_/ {print $3}' | sort) \
     <("$NM" "$OUT_MEM/vmlinux"  | awk '/ __crc_/ {print $3}' | sort) || true
"$NM" "$OUT_MEM/vmlinux" | grep -E ' __crc_zs_' && echo "WARNING: zs_* leaked!" || echo "[OK] zero __crc_zs_* exports"

echo "=== Kernel Version String ==="
strings "$OUT_MEM/arch/arm64/boot/Image" | grep 'Linux version 6.6.89' | tail -n 1

if [[ -d "$AK3_DIR" ]]; then
  cp "$OUT_MEM/arch/arm64/boot/Image" "$AK3_DIR/Image"
  rm -f "$OUT_ZIP"
  (cd "$AK3_DIR" && zip -r9 "$OUT_ZIP" * -x .git .git/* README.md LICENSE)
  ls -lh "$OUT_ZIP"
fi
