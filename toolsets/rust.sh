#!/bin/bash
set -euo pipefail

SCRIPT_DIR=$(dirname "$(readlink -f "$0")")
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/versions.env"

CARGO_BIN=/home/runner/.cargo/bin
RUSTC="${CARGO_BIN}/rustc"
CARGO="${CARGO_BIN}/cargo"

installed_version() {
	runuser -u runner -- "$RUSTC" --version | awk '{print $2}'
}

rust_tools_ok() {
	runuser -u runner -- env PATH="${CARGO_BIN}:${PATH}" "$CARGO" fmt --version >/dev/null || return 1
	runuser -u runner -- env PATH="${CARGO_BIN}:${PATH}" "$CARGO" clippy --version >/dev/null || return 1
	command -v mold >/dev/null || return 1
	mold --version >/dev/null || return 1
	[[ -x /usr/local/bin/sccache ]] || return 1
	[[ $(/usr/local/bin/sccache --version | awk '{ print $2 }') == "$SCCACHE_VERSION" ]] || return 1
	[[ -x /usr/local/bin/cargo-nextest ]] || return 1
	[[ $(/usr/local/bin/cargo-nextest --version | awk 'NR == 1 { print $2 }') == "$CARGO_NEXTEST_VERSION" ]] || return 1
}

if [[ -x $RUSTC ]]; then
	version=$(installed_version)
	if [[ $version == "$RUST_VERSION" ]] && rust_tools_ok; then
		path_prepend "$CARGO_BIN"
		toolset_done rust "$version"
		exit 0
	fi
fi

tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT
# runner runs the installer, and mktemp creates the directory for root only.
chmod 0755 "$tmpdir"
installer="${tmpdir}/rustup-init"
fetch_verified "$RUSTUP_URL" sha256 "$RUSTUP_INIT_SHA256" "$installer"
chmod +x "$installer"

apt_install mold

sccache_archive="${tmpdir}/sccache.tar.gz"
fetch_verified "$SCCACHE_URL" sha256 "$SCCACHE_SHA256" "$sccache_archive"
tar -xzf "$sccache_archive" -C "$tmpdir" --strip-components=1 "sccache-v${SCCACHE_VERSION}-x86_64-unknown-linux-musl/sccache"
install -m 0755 "${tmpdir}/sccache" /usr/local/bin/sccache

nextest_archive="${tmpdir}/cargo-nextest.tar.gz"
fetch_verified "$CARGO_NEXTEST_URL" sha256 "$CARGO_NEXTEST_SHA256" "$nextest_archive"
tar -xzf "$nextest_archive" -C "$tmpdir" cargo-nextest
install -m 0755 "${tmpdir}/cargo-nextest" /usr/local/bin/cargo-nextest

bounded runuser -u runner -- env HOME=/home/runner "$installer" -y --no-modify-path \
	--profile minimal --default-toolchain "$RUST_VERSION" \
	--component rustfmt --component clippy

path_prepend "$CARGO_BIN"

version=$(installed_version)
if [[ $version != "$RUST_VERSION" ]]; then
	echo "rust.sh: expected ${RUST_VERSION}, got ${version}" >&2
	exit 1
fi

if [[ $(/usr/local/bin/sccache --version | awk '{print $2}') != "$SCCACHE_VERSION" ]]; then
	echo "rust.sh: expected sccache ${SCCACHE_VERSION}, got $(/usr/local/bin/sccache --version)" >&2
	exit 1
fi

if [[ $(/usr/local/bin/cargo-nextest --version | awk 'NR == 1 {print $2}') != "$CARGO_NEXTEST_VERSION" ]]; then
	echo "rust.sh: expected cargo-nextest ${CARGO_NEXTEST_VERSION}, got $(/usr/local/bin/cargo-nextest --version | awk 'NR == 1 {print $2}')" >&2
	exit 1
fi

if ! rust_tools_ok; then
	echo "rust.sh: rustfmt, clippy, mold, sccache or cargo-nextest unavailable" >&2
	exit 1
fi

toolset_done rust "$version"
