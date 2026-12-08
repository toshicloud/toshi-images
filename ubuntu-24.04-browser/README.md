# ubuntu-24.04-browser

Lightweight Linux browser VM image for Toshi live display sandboxes.

Built on top of `ubuntu-24.04.qcow2`, this image adds:

- **Pinned headless Chromium:** `toolsets/playwright-chromium.sh` installs `playwright-core`, Playwright's Chromium and headless shell under `/opt/playwright-browsers`, and the shared libraries they need from the pinned APT snapshot. `/usr/local/bin/chromium` links to the Chromium build. The pins live in `toolsets/playwright.env`; `versions.env` here holds only the image's defaults.
- **On-demand capture hook:** `/usr/libexec/toshi-display-ctl <start|stop|status> [cdp_screencast]` starts one headless Chromium with its DevTools protocol endpoint on `127.0.0.1:9222` (window `1280,720`) for the `cdp_screencast` transport, waits until `/json/version` answers, and stops only the Chromium it started. No desktop compositor or video encoder runs in the guest: frames come from the DevTools screencast.

`toshi-display-ctl` reads these overrides: `TOSHI_CDP_HOST`, `TOSHI_CDP_PORT`, `TOSHI_DISPLAY_WINDOW_SIZE`, `TOSHI_DISPLAY_READY_TIMEOUT` (seconds, default 15), `TOSHI_DISPLAY_STATE_DIR` (default `/tmp/toshi-display-<uid>`) and `TOSHI_CHROMIUM_BIN`. Any transport other than `cdp_screencast` exits with status 2.

The Chrome for Testing builds Playwright downloads come under Google's terms, which grant no redistribution right: an image that carries them is for measurement and own use until that is cleared (see `toolsets/playwright.env`).

## Building

Provide a built `ubuntu-24.04.qcow2` (`BASE_IMAGE`), plus an optional local `TOSHI_GUEST_BIN`; the build needs KVM and network access for the pinned downloads:

```sh
BASE_IMAGE=/path/to/ubuntu-24.04.qcow2 \
./ubuntu-24.04-browser/build.sh
```

The build boots the image once, provisions it, checks the `start`/`status`/`stop` lifecycle of `toshi-display-ctl` as `runner`, and writes `ubuntu-24.04-browser.qcow2` and its `.sha256` to `OUT_DIR`.