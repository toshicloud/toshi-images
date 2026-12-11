#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/versions.env"
# The Playwright and Chromium pins the toolset installs.
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/../toolsets/playwright.env"

CACHE_DIR="${CACHE_DIR:-${XDG_CACHE_HOME:-${HOME}/.cache}/toshi-images}"
OUT_DIR="${OUT_DIR:-${CACHE_DIR}/out}"
WORK_DIR="${OUT_DIR}/work-browser"
SERIAL_LOG="${WORK_DIR}/serial.log"
OUTPUT_IMAGE="${OUT_DIR}/ubuntu-24.04-browser.qcow2"
BASE_IMAGE="${BASE_IMAGE:-${OUT_DIR}/ubuntu-24.04.qcow2}"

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

case "${TOSHI_QEMU_ACCEL}" in
  kvm) QEMU_CPU=host ;;
  tcg) QEMU_CPU=max ;;
  *)
    echo "TOSHI_QEMU_ACCEL must be kvm or tcg (got: ${TOSHI_QEMU_ACCEL})" >&2
    exit 1
    ;;
esac

echo "building ubuntu-24.04-browser: playwright-core ${PLAYWRIGHT_VERSION}, chromium ${PLAYWRIGHT_BROWSER_VERSION} (revision ${PLAYWRIGHT_CHROMIUM_REVISION}) in ${PLAYWRIGHT_BROWSERS_PATH}, CDP port ${CHROMIUM_CDP_PORT}, window ${CHROMIUM_WINDOW_SIZE}"

rm -rf "${WORK_DIR}"
mkdir -p "${WORK_DIR}/seed/toolsets" "${OUT_DIR}"

cp "${TOSHI_GUEST_BIN}" "${WORK_DIR}/seed/toshi-guest"
cp "${SCRIPT_DIR}/toshi-display-ctl" "${WORK_DIR}/seed/toshi-display-ctl"
for file in lib.sh versions.env playwright.env playwright-chromium.sh apt-snapshot.sh; do
  cp "${SCRIPT_DIR}/../toolsets/${file}" "${WORK_DIR}/seed/toolsets/${file}"
done

cat > "${WORK_DIR}/seed/meta-data" <<'EOF'
instance-id: toshi-browser-build
local-hostname: toshi-browser
EOF

cat > "${WORK_DIR}/seed/user-data" <<'EOF'
#cloud-config
runcmd:
  - /usr/local/sbin/toshi-browser-provision

write_files:
  - path: /usr/local/sbin/toshi-browser-provision
    permissions: "0755"
    content: |
      #!/bin/bash
      set -euo pipefail
      trap 'echo "TOSHI-IMAGE-BUILD: FAILED in ${0##*/} at line ${LINENO} (exit $?): ${BASH_COMMAND}" > /dev/ttyS0; systemctl poweroff --no-block' ERR

      mkdir -p /mnt/seed
      mount -o ro /dev/disk/by-label/cidata /mnt/seed

      # The toolset installs Chromium's shared libraries from the pinned
      # snapshot; the stock sources come back before the image is finalized.
      bash /mnt/seed/toolsets/apt-snapshot.sh use /mnt/seed/toolsets/versions.env
      export DEBIAN_FRONTEND=noninteractive
      apt-get update --error-on=any

      install -m0755 /mnt/seed/toshi-guest /usr/local/bin/toshi-guest
      install -m0755 /mnt/seed/toshi-display-ctl /usr/libexec/toshi-display-ctl

      # Pinned playwright-core, Chromium and its runtime libraries; sets
      # PLAYWRIGHT_BROWSERS_PATH in /etc/environment.
      bash /mnt/seed/toolsets/playwright-chromium.sh | tee /dev/ttyS0

      # shellcheck disable=SC1091
      source /mnt/seed/toolsets/playwright.env
      ln -sfn "/opt/playwright-browsers/chromium-${PLAYWRIGHT_CHROMIUM_REVISION}/chrome-linux64/chrome" /usr/local/bin/chromium
      test -x /usr/local/bin/chromium
      /usr/local/bin/chromium --version | tee /dev/ttyS0

      # Verify the guest helper and the on-demand Chromium start/stop
      # lifecycle as runner.
      /usr/local/bin/toshi-guest version | tee /dev/ttyS0
      runuser -u runner -- /usr/libexec/toshi-display-ctl start cdp_screencast | tee /dev/ttyS0
      curl -fsS http://127.0.0.1:9222/json/list >/dev/null
      display_status=$(runuser -u runner -- /usr/libexec/toshi-display-ctl status)
      echo "${display_status}" > /dev/ttyS0
      grep -q 'chromium: running' <<< "${display_status}"
      chromium_pid=$(sed -n 's/^chromium: running (\([0-9]*\))$/\1/p' <<< "${display_status}")
      test -n "${chromium_pid}"
      runuser -u runner -- /usr/libexec/toshi-display-ctl stop cdp_screencast | tee /dev/ttyS0
      display_status=$(runuser -u runner -- /usr/libexec/toshi-display-ctl status)
      echo "${display_status}" > /dev/ttyS0
      grep -q 'chromium: stopped' <<< "${display_status}"
      if kill -0 "${chromium_pid}" 2>/dev/null; then
        echo "chromium (${chromium_pid}) still running after stop" > /dev/ttyS0
        false
      fi
      rm -rf /tmp/toshi-display-*

      bash /mnt/seed/toolsets/apt-snapshot.sh restore
      umount /mnt/seed
      rm -f /usr/local/sbin/toshi-browser-provision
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
  echo "browser image build did not reach DONE marker" >&2
  tail -n 80 "${SERIAL_LOG}" >&2 || true
  exit 1
fi

"${QEMU_IMG}" convert -O qcow2 -c -o compression_type=zstd "${WORK_DIR}/disk.qcow2" "${OUTPUT_IMAGE}.tmp"
mv -f "${OUTPUT_IMAGE}.tmp" "${OUTPUT_IMAGE}"
sha256sum "${OUTPUT_IMAGE}" | tee "${OUTPUT_IMAGE}.sha256"
echo "built: ${OUTPUT_IMAGE}"