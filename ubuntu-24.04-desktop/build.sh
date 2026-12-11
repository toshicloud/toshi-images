#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/versions.env"

CACHE_DIR="${CACHE_DIR:-${XDG_CACHE_HOME:-${HOME}/.cache}/toshi-images}"
OUT_DIR="${OUT_DIR:-${CACHE_DIR}/out}"
WORK_DIR="${OUT_DIR}/work-desktop"
SERIAL_LOG="${WORK_DIR}/serial.log"
OUTPUT_IMAGE="${OUT_DIR}/ubuntu-24.04-desktop.qcow2"
BASE_IMAGE="${BASE_IMAGE:-${OUT_DIR}/ubuntu-24.04.qcow2}"
SELKIES_BIN="${SELKIES_BIN:-}"

TOSHI_QEMU_ACCEL="${TOSHI_QEMU_ACCEL:-kvm}"
BUILD_TIMEOUT="${BUILD_TIMEOUT:-900}"
BUILD_CPUS="${BUILD_CPUS:-4}"
BUILD_MEMORY_MIB="${BUILD_MEMORY_MIB:-4096}"
QEMU_SYSTEM="${QEMU_SYSTEM:-qemu-system-x86_64}"
QEMU_IMG="${QEMU_IMG:-qemu-img}"

qemu_pid=""

require_cmd() {
  local name=$1
  if ! command -v "$name" >/dev/null 2>&1; then
    echo "required tool not found: ${name}" >&2
    exit 1
  fi
}

cleanup() {
  if [[ -n "${qemu_pid}" ]] && kill -0 "${qemu_pid}" 2>/dev/null; then
    kill "${qemu_pid}" 2>/dev/null || true
    wait "${qemu_pid}" 2>/dev/null || true
  fi
}
trap cleanup EXIT

require_cmd "${QEMU_SYSTEM}"
require_cmd "${QEMU_IMG}"
require_cmd genisoimage
require_cmd curl
require_cmd sha256sum

if [[ ! -f "${BASE_IMAGE}" ]]; then
  echo "BASE_IMAGE must point to a built ubuntu-24.04.qcow2 (got: ${BASE_IMAGE})" >&2
  exit 1
fi

if [[ -z "${TOSHI_GUEST_BIN:-}" ]]; then
  "${SCRIPT_DIR}/../fetch-guest.sh" "${OUT_DIR}/guest"
  TOSHI_GUEST_BIN="${OUT_DIR}/guest/toshi-guest"
fi
if [[ ! -f "${TOSHI_GUEST_BIN}" ]]; then
  echo "TOSHI_GUEST_BIN must point to an existing linux/amd64 toshi-guest binary" >&2
  exit 1
fi

if [[ -z "${SELKIES_BIN}" || ! -f "${SELKIES_BIN}" ]]; then
  echo "SELKIES_BIN must point to a prebuilt linux/amd64 GPL-free selkies ${SELKIES_VERSION} binary" >&2
  exit 1
fi

case "${TOSHI_QEMU_ACCEL}" in
  kvm) QEMU_CPU=host ;;
  tcg) QEMU_CPU=max ;;
  *)
    echo "TOSHI_QEMU_ACCEL must be kvm or tcg (got: ${TOSHI_QEMU_ACCEL})" >&2
    exit 1
    ;;
esac

rm -rf "${WORK_DIR}"
mkdir -p "${WORK_DIR}/seed" "${OUT_DIR}"

cp "${TOSHI_GUEST_BIN}" "${WORK_DIR}/seed/toshi-guest"
cp "${SELKIES_BIN}" "${WORK_DIR}/seed/selkies"
cp "${SCRIPT_DIR}/toshi-display-ctl" "${WORK_DIR}/seed/toshi-display-ctl"
cp "${SCRIPT_DIR}/labwc-rc.xml" "${WORK_DIR}/seed/labwc-rc.xml"
cp "${SCRIPT_DIR}/desktop-autostart" "${WORK_DIR}/seed/desktop-autostart"

cat > "${WORK_DIR}/seed/meta-data" <<'EOF'
instance-id: toshi-desktop-build
local-hostname: toshi-desktop
EOF

cat > "${WORK_DIR}/seed/user-data" <<'EOF'
#cloud-config
runcmd:
  - /usr/local/sbin/toshi-desktop-provision

write_files:
  - path: /usr/local/sbin/toshi-desktop-provision
    permissions: "0755"
    content: |
      #!/bin/bash
      set -euo pipefail
      trap 'echo "TOSHI-IMAGE-BUILD: FAILED in ${0##*/} at line ${LINENO} (exit $?): ${BASH_COMMAND}" > /dev/ttyS0; systemctl poweroff --no-block' ERR

      mkdir -p /mnt/seed
      mount -o ro /dev/disk/by-label/cidata /mnt/seed

      export DEBIAN_FRONTEND=noninteractive
      apt-get update --error-on=any
      apt-get install -y --no-install-recommends \
        labwc \
        foot \
        swaybg \
        wlr-randr \
        xwayland \
        dbus-x11 \
        fonts-dejavu-core \
        fonts-liberation \
        htop \
        libgbm1 \
        libdrm2 \
        libwayland-client0 \
        libwayland-server0 \
        libxkbcommon0 \
        libpixman-1-0 \
        libinput10 \
        libvpx9 \
        libsvtav1enc1d1 \
        libdav1d7 \
        libde265-0 \
        libopus0 \
        libpulse0 \
        libasound2t64 \
        libpipewire-0.3-0t64 \
        libegl1 \
        libgl1 \
        libgles2 \
        libgl1-mesa-dri \
        libxtst6 \
        libx11-6 \
        libxfixes3 \
        libxrandr2 \
        libxdamage1 \
        libxext6 \
        libxcb1 \
        libxcb-shm0 \
        libxcb-randr0 \
        libxcb-xfixes0 \
        libxcb-damage0 \
        libxcb-dri3-0 \
        libxcb-present0 \
        libxcb-cursor0 \
        libx11-xcb1

      install -m0755 /mnt/seed/toshi-guest /usr/local/bin/toshi-guest
      install -m0755 /mnt/seed/selkies /usr/local/bin/selkies
      install -m0755 /mnt/seed/toshi-display-ctl /usr/libexec/toshi-display-ctl
      install -d -m0755 /etc/toshi/labwc
      install -m0644 /mnt/seed/labwc-rc.xml /etc/toshi/labwc/rc.xml
      install -m0755 /mnt/seed/desktop-autostart /etc/toshi/desktop-autostart

      # Verify binaries and on-demand labwc + selkies start/stop lifecycle as runner.
      /usr/local/bin/toshi-guest version | tee /dev/ttyS0
      /usr/local/bin/selkies --version | tee /dev/ttyS0
      labwc --version | tee /dev/ttyS0
      runuser -u runner -- /usr/libexec/toshi-display-ctl start selkies_webcodecs | tee /dev/ttyS0
      runuser -u runner -- /usr/libexec/toshi-display-ctl status | tee /dev/ttyS0
      runuser -u runner -- /usr/libexec/toshi-display-ctl stop selkies_webcodecs | tee /dev/ttyS0
      # Stop build-time labwc before finalizing the image.
      pkill -u runner -x labwc || true
      pkill -u runner -x foot || true
      pkill -u runner -x swaybg || true
      rm -rf /tmp/toshi-display-*

      umount /mnt/seed
      rm -f /usr/local/sbin/toshi-desktop-provision
      apt-get clean
      rm -rf /var/lib/apt/lists/*
      cloud-init clean --logs --machine-id
      rm -f /var/lib/dbus/machine-id
      journalctl --rotate
      journalctl --vacuum-time=1s
      find /var/log -type f -exec truncate -s 0 {} +
      rm -rf /tmp/* /var/tmp/*
      sync
      fstrim -av || true
      echo "TOSHI-IMAGE-BUILD: DONE" > /dev/ttyS0
      systemctl poweroff
EOF

genisoimage -quiet -volid cidata -joliet -rock \
  -output "${WORK_DIR}/seed.iso" \
  "${WORK_DIR}/seed"

"${QEMU_IMG}" create -q -f qcow2 -F qcow2 -b "$(realpath "${BASE_IMAGE}")" "${WORK_DIR}/disk.qcow2"

"${QEMU_SYSTEM}" \
  -machine "q35,accel=${TOSHI_QEMU_ACCEL}" \
  -cpu "${QEMU_CPU}" \
  -smp "${BUILD_CPUS}" \
  -m "${BUILD_MEMORY_MIB}" \
  -display none \
  -serial "file:${SERIAL_LOG}" \
  -no-reboot \
  -drive "file=${WORK_DIR}/disk.qcow2,if=virtio,format=qcow2,cache=none,discard=unmap" \
  -drive "file=${WORK_DIR}/seed.iso,if=virtio,media=cdrom,readonly=on" \
  -netdev user,id=net0 \
  -device virtio-net-pci,netdev=net0 &
qemu_pid=$!

deadline=$((SECONDS + BUILD_TIMEOUT))
while kill -0 "${qemu_pid}" 2>/dev/null; do
  if ((SECONDS >= deadline)); then
    echo "build timed out after ${BUILD_TIMEOUT}s" >&2
    tail -n 60 "${SERIAL_LOG}" >&2 || true
    exit 1
  fi
  sleep 2
done
wait "${qemu_pid}" || true
qemu_pid=""

if ! grep -qa 'TOSHI-IMAGE-BUILD: DONE' "${SERIAL_LOG}"; then
  echo "desktop image build did not reach DONE marker" >&2
  tail -n 80 "${SERIAL_LOG}" >&2 || true
  exit 1
fi

"${QEMU_IMG}" convert -O qcow2 -c -o compression_type=zstd "${WORK_DIR}/disk.qcow2" "${OUTPUT_IMAGE}.tmp"
mv -f "${OUTPUT_IMAGE}.tmp" "${OUTPUT_IMAGE}"
sha256sum "${OUTPUT_IMAGE}" | tee "${OUTPUT_IMAGE}.sha256"
echo "built: ${OUTPUT_IMAGE}"
