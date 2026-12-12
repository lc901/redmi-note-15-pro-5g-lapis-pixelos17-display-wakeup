#!/usr/bin/env bash
set -Eeuo pipefail

usage() {
    echo "Usage: $0 INPUT_SYSTEM_IMG OUTPUT_SYSTEM_IMG" >&2
    exit 2
}

[[ $# -eq 2 ]] || usage

for tool in debugfs e2fsck python3 head; do
    command -v "$tool" >/dev/null 2>&1 || {
        echo "Missing required tool: $tool" >&2
        exit 1
    }
done

input="$(realpath -- "$1")"
output="$(realpath -m -- "$2")"
repo_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

[[ -f "$input" ]] || { echo "Input image not found: $input" >&2; exit 1; }
[[ "$input" != "$output" ]] || { echo "Input and output must differ" >&2; exit 1; }
[[ ! -e "$output" ]] || { echo "Refusing to overwrite: $output" >&2; exit 1; }
[[ -d "$(dirname -- "$output")" ]] || {
    echo "Output directory does not exist: $(dirname -- "$output")" >&2
    exit 1
}

filesystem_size="$(
    python3 - "$input" <<'PY'
import os
import struct
import sys

path = sys.argv[1]
size = os.path.getsize(path)
with open(path, "rb") as image:
    image.seek(1024)
    superblock = image.read(1024)
    if len(superblock) != 1024 or superblock[56:58] != b"\x53\xef":
        raise SystemExit("Input is not a raw ext4 filesystem image")

    blocks = struct.unpack_from("<I", superblock, 4)[0]
    log_block_size = struct.unpack_from("<I", superblock, 24)[0]
    if log_block_size > 6:
        raise SystemExit("Unsupported ext4 block size")
    block_size = 1024 << log_block_size

    incompat = struct.unpack_from("<I", superblock, 96)[0]
    blocks_high = struct.unpack_from("<I", superblock, 0x150)[0] if incompat & 0x80 else 0
    filesystem_size = (blocks | (blocks_high << 32)) * block_size

    image.seek(size - 64)
    footer = image.read(64)
    if footer[:4] == b"AVBf":
        original_size = struct.unpack_from(">Q", footer, 12)[0]
        vbmeta_offset = struct.unpack_from(">Q", footer, 20)[0]
        vbmeta_size = struct.unpack_from(">Q", footer, 28)[0]
        if original_size != filesystem_size:
            raise SystemExit("AVB original image size does not match the ext4 filesystem size")
        if vbmeta_offset < original_size or vbmeta_offset + vbmeta_size > size - 64:
            raise SystemExit("AVB footer metadata is outside the expected image range")
        image.seek(vbmeta_offset)
        if vbmeta_size and image.read(4) != b"AVB0":
            raise SystemExit("AVB footer does not point to vbmeta metadata")
    elif filesystem_size != size:
        raise SystemExit("Image has trailing data but no recognized AVB footer")

print(filesystem_size)
PY
)"

echo "Copying $filesystem_size bytes of ext4 filesystem data to $output"
head -c "$filesystem_size" "$input" > "$output"

tmp_dir="$(mktemp -d /tmp/lapis-display-wakeup.XXXXXX)"
trap 'rm -rf -- "$tmp_dir"' EXIT

cp -- "$repo_dir/system/etc/init/lapis-display-wakeup.rc" "$tmp_dir/lapis-display-wakeup.rc"
cp -- "$repo_dir/system/bin/lapis-display-wakeup.sh" "$tmp_dir/lapis-display-wakeup.sh"

for directory in /system/etc/init /system/bin; do
    if ! debugfs -R "stat $directory" "$output" 2>&1 | grep -q '^Inode:'; then
        echo "Required directory is missing from image: $directory" >&2
        exit 1
    fi
done

for target in \
    /system/etc/init/lapis-display-wakeup.rc \
    /system/bin/lapis-display-wakeup.sh; do
    if debugfs -R "stat $target" "$output" 2>&1 | grep -q '^Inode:'; then
        echo "Refusing to replace existing image path: $target" >&2
        exit 1
    fi
done

debugfs -w -R "write $tmp_dir/lapis-display-wakeup.rc /system/etc/init/lapis-display-wakeup.rc" "$output" >/dev/null
debugfs -w -R "write $tmp_dir/lapis-display-wakeup.sh /system/bin/lapis-display-wakeup.sh" "$output" >/dev/null
debugfs -w -R "set_inode_field /system/bin/lapis-display-wakeup.sh mode 0100755" "$output" >/dev/null
debugfs -w -R "set_inode_field /system/bin/lapis-display-wakeup.sh uid 0" "$output" >/dev/null
debugfs -w -R "set_inode_field /system/bin/lapis-display-wakeup.sh gid 0" "$output" >/dev/null
debugfs -w -R "set_inode_field /system/etc/init/lapis-display-wakeup.rc mode 0100644" "$output" >/dev/null
debugfs -w -R "set_inode_field /system/etc/init/lapis-display-wakeup.rc uid 0" "$output" >/dev/null
debugfs -w -R "set_inode_field /system/etc/init/lapis-display-wakeup.rc gid 0" "$output" >/dev/null

for target in \
    /system/etc/init/lapis-display-wakeup.rc \
    /system/bin/lapis-display-wakeup.sh; do
    stat_output="$(debugfs -R "stat $target" "$output" 2>&1)"
    if [[ "$stat_output" != *"Type: regular"* ]]; then
        echo "Failed to inject a regular file at $target" >&2
        echo "$stat_output" >&2
        exit 1
    fi
done

debugfs -R "dump /system/etc/init/lapis-display-wakeup.rc $tmp_dir/installed.rc" "$output" >/dev/null
debugfs -R "dump /system/bin/lapis-display-wakeup.sh $tmp_dir/installed.sh" "$output" >/dev/null
cmp "$tmp_dir/lapis-display-wakeup.rc" "$tmp_dir/installed.rc"
cmp "$tmp_dir/lapis-display-wakeup.sh" "$tmp_dir/installed.sh"

e2fsck -fn "$output"
python3 - "$output" "$filesystem_size" <<'PY'
import os
import sys

path, expected = sys.argv[1], int(sys.argv[2])
if os.path.getsize(path) != expected:
    raise SystemExit("Output size does not match the ext4 filesystem size")
with open(path, "rb") as image:
    image.seek(-64, os.SEEK_END)
    if image.read(4) == b"AVBf":
        raise SystemExit("Output unexpectedly still contains an AVB footer")
print("Verified raw ext4 output without the original AVB footer")
PY

echo "SHA-256:"
sha256sum "$output"
