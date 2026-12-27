#!/bin/bash
# Build and verify one local host-architecture artifact. Never install or launch it.
set -euo pipefail
cd "$(dirname "$0")/.."

mode=${1:-auto}
sdk=$(xcrun --sdk macosx --show-sdk-version)
case "$mode" in
    auto) if (( ${sdk%%.*} >= 26 )); then mode=modern; else mode=legacy; fi ;;
    legacy|modern) ;;
    *) echo "Usage: Packaging/package.sh [auto|legacy|modern]" >&2; exit 2 ;;
esac

if [[ "$mode" == modern ]]; then
    if (( ${sdk%%.*} < 26 )); then
        echo "Modern verification requires macOS SDK 26 or later. Active SDK is $sdk." >&2
        exit 2
    fi
    gate=DISKPILOT_REQUIRE_GLASS
else
    if (( ${sdk%%.*} >= 26 )); then
        echo "Legacy verification requires a pre-26 SDK. Active SDK is $sdk." >&2
        exit 2
    fi
    gate=DISKPILOT_REQUIRE_LEGACY
fi

root=${DISKPILOT_PACKAGE_SCRATCH:-$(mktemp -d "${TMPDIR:-/tmp}/DiskPilotPackage.XXXXXXXX")}
[[ "$root" == /* && -d "$root" && -O "$root" && ! -L "$root" ]] || {
    echo "Use an absolute, private scratch directory owned by the current user." >&2
    exit 2
}
stage=$(mktemp -d "$root/artifact.XXXXXXXX")
printf 'Using %s SDK %s in %s\n' "$mode" "$sdk" "$root"
export TMPDIR="$stage/tmp" CLANG_MODULE_CACHE_PATH="$root/modules" SWIFTPM_MODULECACHE_OVERRIDE="$root/modules"
mkdir "$TMPDIR"
flags=(--scratch-path "$root/build" --cache-path "$root/cache" --manifest-cache none -j 2 -Xswiftc "-D$gate")
swift --version
swift test "${flags[@]}" --disable-xctest --no-parallel
debug=$(swift build "${flags[@]}" --show-bin-path)
swift build -c release "${flags[@]}" -Xswiftc -module-cache-path -Xswiftc "$debug/ModuleCache"
bin=$(swift build -c release "${flags[@]}" --show-bin-path)

app="$stage/Puzz.app"
plist="$app/Contents/Info.plist"
binary="$app/Contents/MacOS/Puzz"
icons="$stage/Puzz.iconset"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$icons"
cp Resources/Info.plist "$plist"
cp "$bin/DiskPilot" "$binary"
for locale in en zh-Hans zh-Hant ja ko fr ru es ar; do
    folder="$locale.lproj"
    plutil -lint "Sources/DiskPilotCore/Resources/$folder/Localizable.strings"
    cp -R "Sources/DiskPilotCore/Resources/$folder" "$app/Contents/Resources/"
done
sips -s format png Resources/Puzz.svg --out "$stage/master.png" >/dev/null
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$stage/master.png" --out "$icons/icon_${size}x${size}.png" >/dev/null
    sips -z "$((size * 2))" "$((size * 2))" "$stage/master.png" --out "$icons/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$icons" -o "$app/Contents/Resources/Puzz.icns"

plutil -lint "$plist"
[[ $(plutil -extract LSUIElement raw "$plist") == true ]]
[[ $(plutil -extract CFBundleExecutable raw "$plist") == Puzz && -x "$binary" ]]
[[ -s "$app/Contents/Resources/$(plutil -extract CFBundleIconFile raw "$plist")" ]]
lipo "$binary" -verify_arch "$(uname -m)"
metadata=$(xcrun vtool -show-build "$binary")
printf '%s\n' "$metadata"
[[ $(awk '$1 == "minos" {print $2}' <<< "$metadata") == "$(plutil -extract LSMinimumSystemVersion raw "$plist")" ]]
[[ $(awk '$1 == "sdk" {print $2}' <<< "$metadata") == "$sdk" ]]
# Distribution copies must not expose the build machine's home directory.
/usr/bin/strip -S "$binary"
if LC_ALL=C grep -a -q '/Users/' "$binary"; then
    echo "A local home path remains in the executable" >&2
    exit 1
fi
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict --verbose=2 "$app"
printf 'Verified local bundle at %s\n' "$app"
