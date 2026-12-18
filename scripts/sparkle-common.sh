# Shared by the release scripts: where the repo, the app project and Sparkle's tools are.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_DIR="$ROOT/app"
DIST="$ROOT/dist"

# Sparkle's command-line tools, from the package Xcode resolved into app/build.
sparkle_tool() {
    local name="$1" tool
    tool="$(find "$APP_DIR/build/SourcePackages/artifacts" -path "*/Sparkle/bin/$name" -type f 2>/dev/null | head -n 1)"
    if [ -z "$tool" ]; then
        echo "Resolving Swift packages to find Sparkle's $name…" >&2
        (cd "$APP_DIR" && xcodegen generate >/dev/null && \
            xcodebuild -resolvePackageDependencies -project Penda.xcodeproj -scheme Penda -derivedDataPath build >/dev/null)
        tool="$(find "$APP_DIR/build/SourcePackages/artifacts" -path "*/Sparkle/bin/$name" -type f 2>/dev/null | head -n 1)"
    fi
    [ -n "$tool" ] || { echo "Sparkle's $name was not found." >&2; exit 1; }
    echo "$tool"
}
