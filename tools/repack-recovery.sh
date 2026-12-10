#!/usr/bin/env bash
# Finalizes the compiled recovery root, verifies OEM/ELF/VINTF/fstab closure,
# and packs a signed 100 MiB header-v4 LZ4-HC recovery.img for POCO F9 Ultra (songyuan).
set -euo pipefail

DEVICE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
TOP_DIR="$(cd -- "${DEVICE_DIR}/../../.." && pwd -P)"
PRODUCT_OUT="${1:-${OUT_DIR:-${TOP_DIR}/out}/target/product/songyuan}"
OUTPUT_IMAGE="${2:-${PRODUCT_OUT}/yarp-songyuan-recovery.img}"

HOST_BIN="${PRODUCT_OUT%/target/product/songyuan}/host/linux-x86/bin"
MKBOOTFS="${HOST_BIN}/mkbootfs"
MKBOOTIMG="${HOST_BIN}/mkbootimg"
AVBTOOL="${HOST_BIN}/avbtool"
LZ4_BIN="$(command -v lz4 || echo "${HOST_BIN}/lz4")"

RECOVERY_PARTITION_SIZE=104857600
AVB_KEY="${TOP_DIR}/external/avb/test/data/testkey_rsa4096.pem"

for tool in "$MKBOOTFS" "$MKBOOTIMG" "$AVBTOOL" "$LZ4_BIN"; do
    if [[ ! -x "$tool" ]]; then
        echo "ERROR: Required host tool not found or not executable: $tool" >&2
        exit 1
    fi
done

if [[ ! -d "${PRODUCT_OUT}/recovery/root" ]]; then
    echo "ERROR: Compiled recovery root not found: ${PRODUCT_OUT}/recovery/root" >&2
    exit 1
fi

work_dir="$(mktemp -d "${TMPDIR:-/tmp}/yarp-songyuan-pack.XXXXXX")"
trap 'rm -rf "$work_dir"' EXIT

stage_root="${work_dir}/root"
mkdir -p "$stage_root"
rsync -a "${PRODUCT_OUT}/recovery/root/" "${stage_root}/"

echo "=== Auditing and finalizing Songyuan recovery root ==="
python3 - "$DEVICE_DIR" "$PRODUCT_OUT" "$stage_root" <<'PY'
import collections
import os
import re
import shutil
import subprocess
import sys
import xml.etree.ElementTree as ET
from pathlib import Path, PurePosixPath

dt = Path(sys.argv[1]).resolve()
product_out = Path(sys.argv[2]).resolve()
root = Path(sys.argv[3]).resolve()


def make_words(text: str, name: str) -> list[str]:
    lines = text.splitlines()
    for i, line in enumerate(lines):
        if line.startswith(name + " :="):
            words: list[str] = []
            for cur in lines[i:]:
                val = cur.split(":=", 1)[1] if cur == lines[i] else cur
                cont = val.rstrip().endswith("\\")
                words.extend(val.rstrip().rstrip("\\").split())
                if not cont:
                    return words
    raise RuntimeError(f"Missing variable in device.mk: {name}")


def ensure_real_parent(base: Path, rel: str) -> Path:
    cur = base
    parts = Path(rel).parts
    for part in parts[:-1]:
        cur = cur / part
        if cur.is_symlink():
            cur.unlink()
            cur.mkdir(parents=True, exist_ok=True)
        elif not cur.exists():
            cur.mkdir(parents=True, exist_ok=True)
    return base / rel


device_mk = (dt / "device.mk").read_text()
oem_groups = (
    "SONGYUAN_NATIVE_SERVICES",
    "SONGYUAN_NATIVE_LIBRARIES",
    "SONGYUAN_NATIVE_CONFIG",
)
oem_files = [p for g in oem_groups for p in make_words(device_mk, g)]
if "vendor/lib64/libbinder.so" in oem_files:
    raise RuntimeError("vendor/lib64/libbinder.so must not be selected in device.mk")

restored = []
for rel in oem_files:
    src = dt / "prebuilt" / rel
    if not src.is_file():
        raise RuntimeError(f"Missing stock prebuilt OEM file: {src}")
    dst = ensure_real_parent(root, rel)
    if dst.is_symlink():
        dst.unlink()
    if not dst.is_file() or dst.read_bytes() != src.read_bytes():
        shutil.copy2(src, dst)
        restored.append(rel)

# Ensure overlay files from device/xiaomi/songyuan/recovery/root survived rsync
for rel in make_words(device_mk, "SONGYUAN_RECOVERY_FILE_PATHS"):
    src = dt / "recovery/root" / rel
    if not src.is_file():
        raise RuntimeError(f"Missing recovery overlay file: {src}")
    dst = ensure_real_parent(root, rel)
    if dst.is_symlink():
        dst.unlink()
    if not dst.is_file():
        shutil.copy2(src, dst)
        restored.append(rel)

# Ensure selected kernel modules and modules.dep are present
for mod in make_words(device_mk, "SONGYUAN_MODULE_CLOSURE"):
    src = dt / "prebuilt/vendor_dlkm/lib/modules" / mod
    dst = ensure_real_parent(root, f"vendor/lib/modules/1.1/{mod}")
    if not dst.is_file():
        shutil.copy2(src, dst)
        restored.append(f"vendor/lib/modules/1.1/{mod}")
dep_dst = ensure_real_parent(root, "vendor/lib/modules/1.1/modules.dep")
if not dep_dst.is_file():
    shutil.copy2(dt / "prebuilt/vendor_dlkm/lib/modules/modules.dep", dep_dst)

# Never ship vendor VNDR libbinder.so; use same-build system/lib64/libbinder.so (SYST)
vendor_binder = root / "vendor/lib64/libbinder.so"
if vendor_binder.exists() or vendor_binder.is_symlink():
    vendor_binder.unlink()
if not (root / "system/lib64/libbinder.so").is_file():
    raise RuntimeError("Missing same-build system/lib64/libbinder.so")

# Ensure init.recovery.mksh.rc is present if referenced by init.rc
mksh_rc = root / "init.recovery.mksh.rc"
if not mksh_rc.is_file():
    mksh_rc.write_bytes(b"on init\n    export ENV /etc/mkshrc\n")

# Inject recovery-only LD_PRELOAD for libsongyuan_memset_compat.so when present
preload_lib = "/system/lib64/libsongyuan_memset_compat.so"
init_rc = root / "system/etc/init/hw/init.rc"
if (root / preload_lib.lstrip("/")).is_file() and init_rc.is_file():
    text = init_rc.read_text()
    m = re.search(r"(?m)^service[ \t]+recovery[ \t]+/system/bin/recovery(?:[ \t]+[^\r\n]*)?$", text)
    if not m:
        raise RuntimeError("service recovery stanza not found in system/etc/init/hw/init.rc")
    rest = text[m.end():]
    bnd = re.search(r"(?m)^(?:service|on|import)[ \t]+", rest)
    stanza = rest[:bnd.start()] if bnd else rest
    if "LD_PRELOAD" not in stanza:
        nl = "\r\n" if "\r\n" in text else "\n"
        text = text[:m.end()] + nl + f"    setenv LD_PRELOAD {preload_lib}" + rest
        init_rc.write_text(text)

# Enforce executable bits on all HAL binaries and shell scripts
for bindir in ("vendor/bin", "vendor/bin/hw", "odm/bin", "odm/bin/hw"):
    d = root / bindir
    if d.is_dir():
        for item in d.iterdir():
            if item.is_file() and not item.is_symlink():
                item.chmod(0o755)
for shdir in ("system/bin", "odm/bin"):
    d = root / shdir
    if d.is_dir():
        for item in d.glob("*.sh"):
            if item.is_file() and not item.is_symlink():
                item.chmod(0o755)

# Verify critical configs: fstab (no AVB, FBE v2), ueventd, VINTF, file_contexts, no Wi-Fi
fstab_dst = ensure_real_parent(root, "system/etc/recovery.fstab")
fstab_src = dt / "recovery.fstab"
shutil.copy2(fstab_src, fstab_dst)
fstab_text = fstab_dst.read_text()
avb_re = re.compile(r"(?:^|[,\s])avb(?:=[^,\s]+)?(?:[,\s]|$)", re.I)
if avb_re.search(fstab_text):
    raise RuntimeError("AVB flag detected in recovery.fstab")
for tok in ("/mnt/vendor/mi_ext", "inlinecrypt",
            "fileencryption=aes-256-xts:aes-256-cts:v2+inlinecrypt_optimized+wrappedkey_v0",
            "metadata_encryption=aes-256-xts:wrappedkey_v0", "/usb_otg auto"):
    if tok not in fstab_text:
        raise RuntimeError(f"Required fstab token missing: {tok}")

ueventd_text = (root / "vendor/etc/ueventd.rc").read_text()
for needle in ("/dev/smcinvoke", "/dev/qseecom", "drmrpc"):
    if needle not in ueventd_text:
        raise RuntimeError(f"vendor/etc/ueventd.rc missing {needle}")

vintf_text = (root / "vendor/etc/vintf/manifest.xml").read_text()
ET.fromstring(vintf_text)
for fqname in ("IGatekeeper/default", "ISecureElement/eSE1",
               "ISecureClock/default", "ISharedSecret/default"):
    if fqname not in vintf_text:
        raise RuntimeError(f"vendor/etc/vintf/manifest.xml missing {fqname}")

ctx_candidates = [
    root / "file_contexts",
    root / "vendor_file_contexts",
    root / "plat_file_contexts",
    root / "odm_file_contexts",
    root / "vendor/etc/selinux/vendor_file_contexts",
    root / "system/etc/selinux/plat_file_contexts",
]
contexts_text = "\n".join(p.read_text(errors="ignore") for p in ctx_candidates if p.is_file())
if not re.search(r"(?m)^/dev/block/sda12\s+u:object_r:misc_block_device:s0\s*$", contexts_text):
    raise RuntimeError("file_contexts missing /dev/block/sda12 misc_block_device label")

for entry in root.rglob("*"):
    if entry.is_file():
        low = entry.name.lower()
        if any(term in low for term in ("qca_cld", "cnss2", "wpa_supplicant", "wlan_firmware")):
            raise RuntimeError(f"Unexpected Wi-Fi file in recovery root: {entry}")

# Audit DT_NEEDED closure of all recovery, vendor, and odm AArch64 ELFs
search_dirs = (
    "system/lib64",
    "lib64",
    "system_ext/lib64",
    "product/lib64",
    "vendor/lib64",
    "vendor/lib64/hw",
    "odm/lib64",
    "odm/lib64/hw",
)


def readelf(path: Path, flag: str) -> str:
    proc = subprocess.run(["readelf", flag, str(path)], capture_output=True, text=True)
    if proc.returncode != 0:
        raise RuntimeError(f"readelf {flag} failed on {path}: {proc.stderr[-200:]}")
    return proc.stdout


def needed_libs(elf: Path) -> list[str]:
    if "AArch64" not in readelf(elf, "-h"):
        raise RuntimeError(f"Non-AArch64 ELF: {elf}")
    return re.findall(r"\(NEEDED\).*?\[([^\]]+)\]", readelf(elf, "-d"))


def follow_inside(base: Path, path: Path) -> Path | None:
    cur = path
    for _ in range(12):
        if not cur.is_symlink():
            break
        target = os.readlink(cur)
        cur = (base / target.lstrip("/")) if target.startswith("/") else (cur.parent / target)
    if not cur.is_file():
        return None
    resolved = cur.resolve()
    if not resolved.is_relative_to(base):
        return None
    return resolved


def resolve_soname(name: str) -> Path | None:
    if "/" in name or name != PurePosixPath(name).name:
        raise RuntimeError(f"Invalid DT_NEEDED SONAME: {name}")
    for d in search_dirs:
        cand = root / d / name
        if cand.is_file() or cand.is_symlink():
            resolved = follow_inside(root, cand)
            if resolved is not None:
                return resolved
    for fallback in (product_out / "system/lib64" / name, product_out / "system_ext/lib64" / name):
        if fallback.is_file() or fallback.is_symlink():
            resolved = follow_inside(product_out, fallback)
            if resolved is not None:
                dst = ensure_real_parent(root, f"system/lib64/{name}")
                shutil.copy2(resolved, dst)
                return dst
    return None


bins = []
for bin_dir in ("system/bin", "vendor/bin", "odm/bin"):
    d = root / bin_dir
    if not d.is_dir():
        continue
    for cand in sorted(d.rglob("*")):
        if not cand.is_file() or cand.is_symlink():
            continue
        with cand.open("rb") as fp:
            hdr = fp.read(20)
        if hdr.startswith(b"\x7fELF") and len(hdr) >= 20 and hdr[18:20] == b"\xb7\x00":
            bins.append(cand)

queue = collections.deque(bins)
seen = set()
missing = collections.defaultdict(list)
while queue:
    elf = queue.popleft()
    key = str(elf.resolve())
    if key in seen:
        continue
    seen.add(key)
    for soname in needed_libs(elf):
        prov = resolve_soname(soname)
        if prov is None:
            missing[soname].append(elf.relative_to(root).as_posix())
        else:
            queue.append(prov)

if missing:
    detail = "; ".join(f"{k} <- {v[:3]}" for k, v in sorted(missing.items()))
    raise RuntimeError(f"Unresolved DT_NEEDED SONAMEs in recovery root: {detail}")

print(
    f"PASS: Songyuan recovery root verified "
    f"(OEM={len(oem_files)}, restored={len(restored)}, ELFs={len(seen)}, missing_libs=0)"
)
PY

# Refresh ramdisk inventory files after root finalization
(
    cd "$stage_root"
    find . | sed 's|^\./||' | sed '/lib\/modules\//d' > ramdisk-files.txt
    find . -type f | sed 's|^\./||' | grep -vE '^(ramdisk-files\.sha256sum|prop\.default|linkerconfig/ld\.config\.txt)$' | grep -v 'lib/modules/' | sort | xargs -d '\n' sha256sum > ramdisk-files.sha256sum
)

echo "=== Packing CPIO and LZ4-HC legacy ramdisk ==="
ramdisk_cpio="${work_dir}/ramdisk-recovery.cpio"
ramdisk_lz4="${work_dir}/ramdisk-recovery.img"
"$MKBOOTFS" -d "${PRODUCT_OUT}/system" "$stage_root" > "$ramdisk_cpio"
"$LZ4_BIN" -l -12 --favor-decSpeed -f "$ramdisk_cpio" "$ramdisk_lz4"

cpio_bytes=$(stat -c '%s' "$ramdisk_cpio")
lz4_bytes=$(stat -c '%s' "$ramdisk_lz4")
printf "  Uncompressed CPIO : %8.2f MiB (%d bytes)\n" "$(awk "BEGIN{print $cpio_bytes/1048576}")" "$cpio_bytes"
printf "  LZ4-HC ramdisk    : %8.2f MiB (%d bytes) / 100.00 MiB\n" "$(awk "BEGIN{print $lz4_bytes/1048576}")" "$lz4_bytes"

if (( lz4_bytes >= RECOVERY_PARTITION_SIZE - 131072 )); then
    echo "ERROR: Compressed ramdisk (${lz4_bytes} bytes) exceeds 100 MiB recovery partition budget" >&2
    exit 1
fi

echo "=== Building header-v4 ramdisk-only recovery.img ==="
unsigned_img="${work_dir}/recovery.img"
"$MKBOOTIMG" \
    --ramdisk "$ramdisk_lz4" \
    --pagesize 4096 \
    --header_version 4 \
    --os_version 99.87.36 \
    --os_patch_level 2099-12 \
    --output "$unsigned_img"

fp="$(cat "${PRODUCT_OUT}/build_fingerprint.txt" 2>/dev/null || echo "POCO/songyuan_global/songyuan:16/BP2A.250605.031.A2/yarp:eng/test-keys")"
avb_args=(
    --image "$unsigned_img"
    --partition_size "$RECOVERY_PARTITION_SIZE"
    --partition_name recovery
    --prop "com.android.build.recovery.fingerprint:${fp}"
    --prop "com.android.build.boot.os_version:99.87.36"
    --prop "com.android.build.boot.security_patch:2099-12-31"
)
if [[ -f "$AVB_KEY" ]]; then
    avb_args+=(
        --key "$AVB_KEY"
        --algorithm SHA256_RSA4096
        --rollback_index 1782864000
    )
fi
"$AVBTOOL" add_hash_footer "${avb_args[@]}"

echo "=== Verifying final recovery.img ==="
final_size=$(stat -c '%s' "$unsigned_img")
if [[ "$final_size" -ne "$RECOVERY_PARTITION_SIZE" ]]; then
    echo "ERROR: Expected ${RECOVERY_PARTITION_SIZE} bytes, got ${final_size}" >&2
    exit 1
fi
magic8="$(xxd -p -l 8 "$unsigned_img")"
if [[ "$magic8" != "414e44524f494421" ]]; then
    echo "ERROR: Invalid Android boot header magic: ${magic8}" >&2
    exit 1
fi
"$AVBTOOL" info_image --image "$unsigned_img"
"$AVBTOOL" verify_image --image "$unsigned_img"

mkdir -p "$(dirname "$OUTPUT_IMAGE")"
cp -f "$unsigned_img" "$OUTPUT_IMAGE"
echo "Successfully built: $OUTPUT_IMAGE (${final_size} bytes)"
