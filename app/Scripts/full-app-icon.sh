#!/bin/bash
# Step I1: the app icon in the Dock.
#
# Xcode's actool writes AppIcon.icns with the small sizes only (16, 32, 128 and 256 px) and puts
# the rest in Assets.car. This phase runs after Copy Bundle Resources, so after actool, and
# writes AppIcon.icns again from the appiconset's own PNGs (the AppIcon board, rendered by
# Scripts/make-app-icon.swift): all ten images, 16 to 1024 px.
#
# It then touches the bundle. macOS caches an app's icon (the Dock's tile cache, Icon Services)
# under its path, version and the bundle's date, and Xcode's incremental builds never change the
# bundle folder's own date: an icon added later stayed hidden behind the tile cached without one.
set -euo pipefail

source_set="${SRCROOT}/Resources/Assets.xcassets/AppIcon.appiconset"
iconset="${DERIVED_FILE_DIR}/AppIcon.iconset"
target="${TARGET_BUILD_DIR}/${UNLOCALIZED_RESOURCES_FOLDER_PATH}/AppIcon.icns"

names=(icon_16x16 icon_16x16@2x icon_32x32 icon_32x32@2x icon_128x128 icon_128x128@2x
       icon_256x256 icon_256x256@2x icon_512x512 icon_512x512@2x)
sizes=(16 32 32 64 128 256 256 512 512 1024)

rm -rf "${iconset}"
mkdir -p "${iconset}"
for i in "${!names[@]}"; do
    png="${source_set}/${names[$i]}.png"
    width=$(sips -g pixelWidth "${png}" | awk '/pixelWidth/ { print $2 }')
    height=$(sips -g pixelHeight "${png}" | awk '/pixelHeight/ { print $2 }')
    if [[ "${width}" != "${sizes[$i]}" || "${height}" != "${sizes[$i]}" ]]; then
        echo "error: ${names[$i]}.png is ${width}x${height} px, not ${sizes[$i]} px: run Scripts/make-app-icon.swift"
        exit 1
    fi
    cp "${png}" "${iconset}/${names[$i]}.png"
done

iconutil -c icns "${iconset}" -o "${target}"
touch "${TARGET_BUILD_DIR}/${WRAPPER_NAME}"
echo "AppIcon.icns: 10 images, 16 to 1024 px"
