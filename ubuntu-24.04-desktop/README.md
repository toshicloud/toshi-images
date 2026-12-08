# ubuntu-24.04-desktop

Linux desktop VM image for Toshi live display sandboxes.

Built on top of `ubuntu-24.04.qcow2`, this image adds:

- **Headless Wayland compositor:** `labwc` launched with `WLR_BACKENDS=headless` and `WLR_RENDERER=pixman` (CPU-only rendering with zero host GPU emulation) plus `xwayland`, `foot`, and `wlr-randr`.
- **GPL-free Selkies 2.x streaming server:** `selkies` built with `pixelflux` using BSD-licensed Cisco `OpenH264` (software H.264), BSD-licensed `kvazaar`, and vendored `libjpeg-turbo` JPEG stripes.
- **On-demand capture hook:** `/usr/libexec/toshi-display-ctl` starts `labwc` on first viewer attach and starts/stops `selkies` strictly on viewer presence (`0` viewers = `0%` encode CPU while keeping `labwc` windows alive across reconnects).

## Building

Provide a built `ubuntu-24.04.qcow2` (`BASE_IMAGE`) and a prebuilt GPL-free `selkies` binary (`SELKIES_BIN`), plus an optional local `TOSHI_GUEST_BIN`:

```sh
BASE_IMAGE=/path/to/ubuntu-24.04.qcow2 \
SELKIES_BIN=/path/to/selkies-2.3.0-nogpl-amd64 \
./ubuntu-24.04-desktop/build.sh
```
