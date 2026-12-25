#!/usr/bin/env bash
# CI-only toolchain installation. Keep the pinned official binary when the
# release host is healthy; otherwise build the exact upstream release commit.
# The source path is useful because nim-lang.org can return a gateway error
# even while GitHub is reachable. Never extract an unchecked download.
set -euo pipefail
: "${NIM_VERSION:?}" "${NIM_LINUX_SHA256:?}" "${NIM_SOURCE_COMMIT:?}" "${GITHUB_PATH:?}"
work="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/donkey-nim.XXXXXXXX")"
archive="$work/nim.tar.xz"
url="https://nim-lang.org/download/nim-${NIM_VERSION}-linux_x64.tar.xz"
if curl -fsSL --connect-timeout 15 --max-time 90 --retry 1 "$url" -o "$archive" &&
   printf '%s  %s\n' "$NIM_LINUX_SHA256" "$archive" | sha256sum -c -; then
  install="$work/release"
  mkdir -p "$install"
  tar -xJf "$archive" -C "$install" --strip-components=1
else
  echo "::warning::Pinned Nim binary unavailable; building v${NIM_VERSION} from verified upstream source"
  install="$work/source"
  git clone --depth 1 --branch "v${NIM_VERSION}" https://github.com/nim-lang/Nim.git "$install"
  test "$(git -C "$install" rev-parse HEAD)" = "$NIM_SOURCE_COMMIT"
  (
    cd "$install"
    # Same pinned C-source bootstrap and compiler boot as Nim build_all.sh,
    # but build only Nimble, not nimsuggest/debug compiler/other CI tools.
    sh -c '. ci/funs.sh; nimBuildCsourcesIfNeeded'
    bin/nim c --noNimblePath --skipUserCfg --skipParentCfg --hints:off koch
    ./koch boot -d:release --skipUserCfg --skipParentCfg --hints:off
    ./koch nimble --skipUserCfg --skipParentCfg --hints:off
  )
fi
export PATH="$install/bin:$HOME/.nimble/bin:$PATH"
nim --version | grep -F "Nim Compiler Version ${NIM_VERSION} "
nimble --version
printf '%s\n' "$install/bin" "$HOME/.nimble/bin" >> "$GITHUB_PATH"
