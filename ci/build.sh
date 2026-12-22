#!/bin/bash
# Fetch, build and package Vst3Host-unsigned.ipa.
set -eo pipefail

U=https://github.com/steinbergmedia/vst3sdk.git
git clone --depth 1 --branch v3.7.12_build_20 $U third_party/vst3sdk || git clone --depth 1 $U third_party/vst3sdk
git -C third_party/vst3sdk submodule update --init --depth 1 pluginterfaces public.sdk

curl -fsSL https://github.com/yonaskolb/XcodeGen/releases/latest/download/xcodegen.zip -o /tmp/xg.zip
unzip -qo /tmp/xg.zip -d /tmp

python3 tools/plugins.py prepare
/tmp/xcodegen/bin/xcodegen generate
xcodebuild -project Vst3Host.xcodeproj -scheme Vst3Host -configuration Release -sdk iphoneos \
  -destination 'generic/platform=iOS' -derivedDataPath build/dd CODE_SIGNING_ALLOWED=NO build

mkdir -p build/ipa/Payload
cp -R build/dd/Build/Products/Release-iphoneos/Vst3Host.app build/ipa/Payload/
APP=build/ipa/Payload/Vst3Host.app
python3 tools/plugins.py embed $APP

cat > build/ent.plist <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>com.apple.security.application-groups</key><array><string>group.com.sassy200.vst3host</string></array></dict></plist>
EOF
for f in $APP/Frameworks/*.framework; do codesign -f -s - $f; done
for x in $APP/PlugIns/*.appex; do codesign -f -s - --entitlements build/ent.plist $x; done
codesign -f -s - --entitlements build/ent.plist $APP

(cd build/ipa && zip -qry ../../Vst3Host-unsigned.ipa Payload)
