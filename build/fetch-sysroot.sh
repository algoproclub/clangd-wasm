#!/usr/bin/env bash
set -euo pipefail

package_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
: "${SYSROOT_ARCHIVE_URL:?Set the private archive URL in SYSROOT_ARCHIVE_URL}"
: "${SYSROOT_ARCHIVE_SHA256:?Set the expected SHA-256 in SYSROOT_ARCHIVE_SHA256}"

if ! [[ "$SYSROOT_ARCHIVE_SHA256" =~ ^[[:xdigit:]]{64}$ ]]; then
  echo "SYSROOT_ARCHIVE_SHA256 must be a 64-character SHA-256 digest." >&2
  exit 1
fi

download_dir="$package_root/build/work/sysroot-download"
archive="$download_dir/sysroot.tar.zst"
mkdir -p "$download_dir" "$package_root/build/work"

if [[ "$SYSROOT_ARCHIVE_URL" == file://* ]]; then
  # A release engineer may keep the captured archive on the build machine.
  # Keep this explicit rather than weakening the HTTPS policy for remote input.
  cp "${SYSROOT_ARCHIVE_URL#file://}" "$archive"
else
  curl --fail --location --retry 3 --proto '=https' --tlsv1.2 \
    --output "$archive" "$SYSROOT_ARCHIVE_URL"
fi
actual_sha256=$(shasum -a 256 "$archive" | awk '{print $1}')
if [[ "$actual_sha256" != "$SYSROOT_ARCHIVE_SHA256" ]]; then
  echo "Sysroot archive SHA-256 mismatch." >&2
  echo "Expected: $SYSROOT_ARCHIVE_SHA256" >&2
  echo "Actual:   $actual_sha256" >&2
  exit 1
fi

# Never replace a caller-provided directory. Every invocation receives a new,
# private extraction directory beneath ignored build/work/.
destination=$(mktemp -d "$package_root/build/work/sysroot.XXXXXX")
tar --use-compress-program=unzstd --extract --file "$archive" --directory "$destination" \
  --no-same-owner --no-same-permissions

sysroot="$destination/sysroot"
test -d "$sysroot/usr/include" || {
  echo "The sysroot archive does not contain sysroot/usr/include/." >&2
  exit 1
}

# Drop header trees that C++ solutions never include: Python/PyPy embedding,
# DRM/ALSA/RDMA/systemd uapi and library headers. The archive is verified above
# and stays untouched; only the extracted copy is pruned, so the capture host
# does not need to change. `.` and `..` are never matched by these names.
for unused in drm sound rdma systemd 'python[0-9]*' 'pypy[0-9]*'; do
  for tree in "$sysroot"/usr/include/$unused; do
    [[ -d "$tree" ]] && rm -rf -- "$tree"
  done
done

toolchain="$destination/toolchain.txt"
captured_gcc_version=$(awk -F= '$1 == "gccVersion" { print $2; exit }' "$toolchain")
if [[ -z "$captured_gcc_version" ]]; then
  echo "The sysroot archive does not contain a GCC version in toolchain.txt." >&2
  exit 1
fi
printf 'export SYSROOT_DIR=%q\nexport GCC_VERSION=%q\n' "$sysroot" "$captured_gcc_version" \
  > "$package_root/build/work/sysroot.env"
echo "Verified sysroot extracted to $sysroot"
