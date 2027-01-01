#!/bin/sh
# Gets VLCKit 4 from VideoLAN (a pinned build, checked) and keeps the iPhone and simulator parts only.
set -e
cd "$(dirname "$0")"
NAME=VLCKit-4.0-20261217-1231
SHA=e591ce378ebcb8ee3f8d1317b880cfd9aa40d52a5572a1cf322c8b90de681270
[ -d Vendor/VLCKit.xcframework ] && { echo "VLCKit is there already"; exit 0; }
rm -rf Vendor && mkdir -p Vendor/tmp
curl -sSfL --retry 4 --retry-delay 5 -o Vendor/tmp/vlc.zip "https://download.videolan.org/pub/cocoapods/prod/$NAME.zip"
echo "$SHA  Vendor/tmp/vlc.zip" | shasum -a 256 -c
unzip -qo Vendor/tmp/vlc.zip COPYING.txt 'VLCKit.xcframework/ios-*/VLCKit.framework/*' -d Vendor/tmp
mv Vendor/tmp/COPYING.txt Vendor/VLCKit-COPYING.txt
xcodebuild -create-xcframework -output Vendor/VLCKit.xcframework \
  -framework Vendor/tmp/VLCKit.xcframework/ios-arm64/VLCKit.framework \
  -framework Vendor/tmp/VLCKit.xcframework/ios-arm64_x86_64-simulator/VLCKit.framework
rm -rf Vendor/tmp
