#!/usr/bin/env bash
# The Linux counterpart of tools\codegen.ps1: checks the game files, then generates the recompiled C++ into
# generated/default (or generated/tu6) with ReXGlue's codegen and records its inputs in the same stamp format, so
# tools/check-guest-code.sh, tools/build.sh and tools\build.ps1 accept the result. This is the only Linux entry point that
# regenerates the guest code.
#
#   tools/codegen.sh                              the base game, from game/assets/Default.xex
#   tools/codegen.sh tu6 [--update-package FILE]  Title Update 6: Default.xex with Default.xexp applied, in out/tu6/game
#
# The SDK comes from tools/rexglue/linux-amd64 (downloaded and checked against baseline.env when missing). When a patch in
# patches/rexglue-sdk changes src/codegen, the codegen tool is built from the patched source first
# (tools/build-patched-rexruntime.sh --codegen; network and the tools/setup-linux-build-env.sh packages). For tu6,
# --update-package names the Title Update 6 package; the port's own installer takes the patch out of it. Without it an
# earlier out/tu6/game/Default.xexp is used.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PATCH_DIR="$ROOT/patches/rexglue-sdk"
SDK_PARENT="$ROOT/tools/rexglue"
SDK="$SDK_PARENT/linux-amd64"
# The supported game files (tools\codegen-inputs.ps1 holds the same values).
XEX_SHA256=7AAA7A8920D1C3C737E58CF583DEBAFE6013BE0A96BEC3EC136E5DE7E3377E5A
XEXP_SHA256=A0D4FE06D6A4A2FD96D18F5DE426F761FE1B8CCE5D5BC7F981D738C3519C819E
BASE_XEX=game/assets/Default.xex

fail() { echo "ERROR: $*" >&2; exit 1; }
sha_upper() { sha256sum "$1" | cut -d' ' -f1 | tr 'a-f' 'A-F'; }
baseline() { sed -n "s|^$1=||p" "$PATCH_DIR/baseline.env" | tr -d '\r'; }

BUILD=default
UPDATE_PACKAGE=""
while [ $# -gt 0 ]; do
  case "$1" in
    default | tu6) BUILD="$1" ;;
    --update-package) UPDATE_PACKAGE="${2:?--update-package needs a file}"; shift ;;
    -h | --help) sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) fail "unexpected argument $1 (usage: $0 [default|tu6] [--update-package FILE])" ;;
  esac
  shift
done
[ -z "$UPDATE_PACKAGE" ] || [ "$BUILD" = tu6 ] || fail "--update-package only applies to tu6"
[ "$(uname -s)" = Linux ] || fail "runs on Linux only (tools\\codegen.ps1 is the Windows script)"

# The same per-build table as tools\codegen-inputs.ps1. Keys are the repository-relative paths the stamp records.
case "$BUILD" in
  default)
    MANIFEST=crackdown_manifest.toml; XEX="$BASE_XEX"; UPDATE=""
    STAMP=generated/codegen-inputs.stamp; LOG=generated/codegen.log; OUTPUT=generated/default ;;
  tu6)
    MANIFEST=crackdown_tu6_manifest.toml; XEX=out/tu6/game/default.xex; UPDATE=out/tu6/game/Default.xexp
    STAMP=generated/codegen-inputs-tu6.stamp; LOG=generated/codegen-tu6.log; OUTPUT=generated/tu6 ;;
esac
cd "$ROOT"
rm -f "$STAMP"

# --- The SDK -----------------------------------------------------------------------------------------------------------
SDK_VERSION="$(baseline SDK_VERSION)"
SDK_ZIP_SHA256="$(baseline SDK_LINUX_ZIP_SHA256)"
[ -n "$SDK_VERSION" ] && [ -n "$SDK_ZIP_SHA256" ] || fail "patches/rexglue-sdk/baseline.env lacks the Linux SDK pin"
ZIP="$SDK_PARENT/rexglue-sdk-$SDK_VERSION-linux-amd64.zip"

check_zip() { [ "$(sha_upper "$ZIP")" = "$SDK_ZIP_SHA256" ] || fail "$ZIP is not the official ReXGlue $SDK_VERSION release"; }
if [ ! -x "$SDK/bin/rexglue" ]; then
  if [ ! -f "$ZIP" ]; then
    mkdir -p "$SDK_PARENT"
    url="https://github.com/rexglue/rexglue-sdk/releases/download/v$SDK_VERSION/rexglue-sdk-$SDK_VERSION-linux-amd64.zip"
    echo "Downloading ReXGlue SDK $SDK_VERSION..."
    if command -v curl >/dev/null; then curl -fL --retry 3 -o "$ZIP.part" "$url"; else wget -O "$ZIP.part" "$url"; fi
    mv -f "$ZIP.part" "$ZIP"
  fi
  check_zip
  unzip -q -o "$ZIP" -d "$SDK_PARENT"
fi
installed="$(sed -n 's/.*set(PACKAGE_VERSION "\([^"]*\)").*/\1/p' "$SDK/lib/cmake/rexglue/rexglueConfigVersion.cmake" 2>/dev/null | head -n 1)"
[ "$installed" = "$SDK_VERSION" ] ||
  fail "tools/rexglue/linux-amd64 has ReXGlue '${installed:-unknown}'; expected $SDK_VERSION (delete it to download again)"
# baseline.env pins the release archive, not the Linux codegen binary, so compare the binary with the archive's copy.
if [ -f "$ZIP" ]; then
  check_zip
  [ "$(unzip -p "$ZIP" linux-amd64/bin/rexglue | sha256sum | cut -d' ' -f1)" = "$(sha256sum "$SDK/bin/rexglue" | cut -d' ' -f1)" ] ||
    fail "$SDK/bin/rexglue is not the stock ReXGlue $SDK_VERSION codegen (delete tools/rexglue/linux-amd64 to extract it again)"
else
  echo "WARNING: $ZIP is gone, so the stock codegen binary cannot be checked against it" >&2
fi

# --- The codegen tool: stock, or built from the patches that touch src/codegen -----------------------------------------
# Named exactly as tools/check-guest-code.sh and tools\codegen-inputs.ps1 name it: from the Windows patch set (common and
# .windows patches), which is what the Windows codegen is built from.
codegen_patches=()
for patch in $(ls "$PATCH_DIR"/*.patch | LC_ALL=C sort); do
  case "$patch" in *.linux.patch) continue ;; esac
  grep -q '^diff --git a/src/codegen/' "$patch" && codegen_patches+=("$patch")
done
TOOL=stock
REXGLUE="$SDK/bin/rexglue"
TOOL_LIBS="$SDK/lib"
if [ "${#codegen_patches[@]}" -gt 0 ]; then
  lines=""
  for patch in "${codegen_patches[@]}"; do
    # The Linux build applies the common and .linux patches; a Windows-only codegen patch would make the two tools differ.
    case "$patch" in *.windows.patch) fail "$(basename "$patch") changes the codegen on Windows only, so Linux cannot reproduce it" ;; esac
    lines+="${lines:+$'\n'}$(basename "$patch")=$(sha_upper "$patch")"
  done
  TOOL="patched-$(printf '%s' "$lines" | sha256sum | cut -c1-12)"
  TOOL_DIR="$ROOT/out/rexglue-codegen/$TOOL"
  if [ ! -x "$TOOL_DIR/rexglue" ] || [ ! -f "$TOOL_DIR/librexruntime.so" ]; then
    echo "Building the ReXGlue codegen from patches/rexglue-sdk ($TOOL)..."
    bash "$ROOT/tools/build-patched-rexruntime.sh" --codegen "$TOOL_DIR"
  fi
  REXGLUE="$TOOL_DIR/rexglue"
  TOOL_LIBS="$TOOL_DIR"
  echo "Using the patched ReXGlue codegen ($TOOL)."
fi
run_rexglue() { LD_LIBRARY_PATH="$TOOL_LIBS${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" "$REXGLUE" "$@"; }
tool_version="$(run_rexglue --version | tr -d '\r' | tail -n 1)"
[ "$tool_version" = "$SDK_VERSION" ] || fail "$REXGLUE reports version '$tool_version'; expected $SDK_VERSION"

# --- The game files ----------------------------------------------------------------------------------------------------
[ -f "$BASE_XEX" ] || fail "missing $BASE_XEX (copy the disc contents into game/assets first)"
hash="$(sha_upper "$BASE_XEX")"
[ "$hash" = "$XEX_SHA256" ] || fail "unsupported Default.xex (SHA-256 $hash); expected $XEX_SHA256 (Crackdown TU0)"
echo "Default.xex is the supported version."

if [ "$BUILD" = tu6 ]; then
  mkdir -p out/tu6/game
  cp -f "$BASE_XEX" "$XEX"
  if [ -n "$UPDATE_PACKAGE" ]; then
    [ -f "$UPDATE_PACKAGE" ] || fail "$UPDATE_PACKAGE does not exist"
    tests_build="$ROOT/out/tests-linux"
    cmake -S tests -B "$tests_build" -G Ninja -DCMAKE_BUILD_TYPE=RelWithDebInfo \
      -DCMAKE_C_COMPILER=clang-20 -DCMAKE_CXX_COMPILER=clang++-20 >/dev/null
    cmake --build "$tests_build" --target crackdown_install_update
    update_root="$ROOT/out/tu6/user_data"
    "$tests_build/crackdown_install_update" "$UPDATE_PACKAGE" "$update_root" ||
      fail "$UPDATE_PACKAGE is not a supported Title Update 6 package"
    cp -f "$update_root/title_update/4D5307DC/Default.xexp" "$UPDATE"
  elif [ ! -f "$UPDATE" ]; then
    fail "pass --update-package with the Title Update 6 package: there is no $UPDATE yet"
  fi
  [ "$(sha_upper "$UPDATE")" = "$XEXP_SHA256" ] || fail "$UPDATE is not Title Update 6's Default.xexp"
  echo "Default.xexp is the supported update."
fi

# The manifests name the XEX in lower case, as Windows reads it. Linux file names are case-sensitive, so a lower-case
# link to the disc's Default.xex is made for the run when the folder has none, and removed afterwards.
manifest_xex="$(sed -n 's/^[[:space:]]*file_path[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$MANIFEST" | head -n 1)"
[ -n "$manifest_xex" ] || fail "$MANIFEST names no entrypoint file_path"
CASE_LINK=""
cleanup() { [ -z "$CASE_LINK" ] || rm -f "$CASE_LINK"; }
trap cleanup EXIT
if [ ! -e "$manifest_xex" ]; then
  actual="$(find "$(dirname "$manifest_xex")" -maxdepth 1 -iname "$(basename "$manifest_xex")" -print -quit 2>/dev/null || true)"
  [ -n "$actual" ] || fail "$manifest_xex (from $MANIFEST) does not exist"
  ln -s "$(basename "$actual")" "$manifest_xex"
  CASE_LINK="$manifest_xex"
fi

# --- Codegen -----------------------------------------------------------------------------------------------------------
mkdir -p "$(dirname "$LOG")"
echo "Generating $OUTPUT with ReXGlue $SDK_VERSION ($TOOL)..."
start=$SECONDS
set +e
# ReXGlue's module fingerprint excludes the codegen binary, so a patched codegen would otherwise be skipped.
run_rexglue codegen --ignore-stamp "$MANIFEST" 2>&1 | tee "$LOG"
status="${PIPESTATUS[0]}"
set -e
echo "codegen exit code $status after $((SECONDS - start)) s (log: $LOG)"
[ "$status" = 0 ] || fail "codegen failed ($status)"
[ -f "$OUTPUT/sources.cmake" ] || fail "codegen succeeded but wrote no $OUTPUT/sources.cmake"

# --- The stamp: as tools\codegen-inputs.ps1 writes it ------------------------------------------------------------------
# The tool line, then "<SHA-256>  <path>" for the manifest, the XEX, the update patch when there is one, and the
# manifest's includes, depth first, each once. LF line ends and no final newline.
toml_includes() {  # file: the quoted paths of its includes arrays
  sed -n 's/^[[:space:]]*includes[[:space:]]*=[[:space:]]*\[\(.*\)\].*/\1/p' "$1" | grep -o "[\"'][^\"']*[\"']" | tr -d "\"'" || true
}
declare -A seen=()
keys=()
add_key() { seen["$1"]=1; keys+=("$1"); }
add_includes() {  # toml file (repository-relative)
  [ -f "$1" ] || return 0
  local folder include path
  folder="$(dirname "$1")"
  while IFS= read -r include; do
    [ -n "$include" ] || continue
    path="$(realpath -m --relative-to="$ROOT" "$ROOT/$folder/$include")"
    [ -z "${seen[$path]:-}" ] || continue
    add_key "$path"
    add_includes "$path"
  done < <(toml_includes "$1")
}
add_key "$MANIFEST"
add_key "$XEX"
[ -z "$UPDATE" ] || add_key "$UPDATE"
add_includes "$MANIFEST"

{
  if [ "$TOOL" = stock ]; then printf 'rexglue  %s' "$SDK_VERSION"; else printf 'rexglue  %s %s' "$SDK_VERSION" "$TOOL"; fi
  for key in "${keys[@]}"; do
    if [ -f "$key" ]; then printf '\n%s  %s' "$(sha_upper "$key")" "$key"; else printf '\nmissing  %s' "$key"; fi
  done
} > "$STAMP"
bash "$ROOT/tools/check-guest-code.sh" "$ROOT" "$BUILD"
