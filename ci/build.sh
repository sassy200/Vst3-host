#!/bin/bash
# Usage: ci/build.sh [setup|collect|smoke|package]  (no argument runs all four in order)
set -eo pipefail
DD=.build/dd
XCODEGEN=/tmp/xcodegen/bin/xcodegen

if [ -z "$1" ]; then
  for stage in setup collect smoke package; do bash "$0" $stage; done
  exit 0
fi

case "$1" in
setup)
  if [ ! -d third_party/vst3sdk/pluginterfaces/base ]; then
    rm -rf third_party/vst3sdk
    U=https://github.com/steinbergmedia/vst3sdk.git
    git clone --depth 1 --branch v3.7.12_build_20 $U third_party/vst3sdk || git clone --depth 1 $U third_party/vst3sdk
    git -C third_party/vst3sdk submodule update --init --depth 1 pluginterfaces public.sdk
  fi
  curl -fsSL https://github.com/yonaskolb/XcodeGen/releases/latest/download/xcodegen.zip -o /tmp/xg.zip
  unzip -qo /tmp/xg.zip -d /tmp
  $XCODEGEN generate
  ;;
collect)
  # Installers too large to commit are attached to the latest GitHub release.
  gh release download --dir BundledPlugins --clobber --pattern '*.dmg' --pattern '*.pkg' --pattern '*.zip' ||
    echo "::warning::no installers downloaded from the latest release"
  python3 tools/collect.py collect
  # Who signed the Pianoteq download, and what it ships beside its program.
  for b in build/collected/*/Pianoteq*.vst3; do
    [ -d "$b" ] || continue
    find "$b" -name '*.dylib' -o -type f -path '*MacOS*'
    codesign --verify --deep --strict --verbose=2 "$b" 2>&1 || true
    codesign -dv --verbose=2 "$b" 2>&1 || true
    find "$b" -name '*.dylib' -exec codesign -dv --verbose=2 {} \; 2>&1 || true
  done
  ;;
smoke)
  # Runs on the unpatched bundles: macOS cannot dlopen a PLATFORM_IOS binary.
  xcodebuild -project Vst3Host.xcodeproj -scheme Vst3SmokeTest -configuration Release \
    -destination 'platform=macOS' -derivedDataPath $DD CODE_SIGNING_ALLOWED=NO build
  codesign -f -s - $DD/Build/Products/Release/Vst3SmokeTest
  python3 tools/collect.py smoke $DD/Build/Products/Release/Vst3SmokeTest
  ;;
package)
  python3 tools/probe_vital.py || echo "::warning::Vital probe failed"
  python3 tools/plugins.py prepare
  rm -rf $DD/Build/Products/Release-iphoneos build/ipa
  xcodebuild -project Vst3Host.xcodeproj -scheme Vst3Host -configuration Release -sdk iphoneos \
    -destination 'generic/platform=iOS' -derivedDataPath $DD CODE_SIGNING_ALLOWED=NO build

  mkdir -p build/ipa/Payload
  cp -R $DD/Build/Products/Release-iphoneos/Vst3Host.app build/ipa/Payload/
  APP=build/ipa/Payload/Vst3Host.app
  python3 tools/plugins.py embed $APP

  # Surge XT's factory presets and wavetables: its plug-ins-only download has none.
  # The tag must match the plug-in version. The third-party banks (about 340 MB) are left out.
  rm -rf build/surge
  git clone -q --depth 1 --branch release_xt_1.3.4 --filter=blob:none --sparse \
    https://github.com/surge-synthesizer/surge.git build/surge
  git -C build/surge sparse-checkout set resources/data
  mkdir -p $APP/SurgeData
  cp -R build/surge/resources/data/. $APP/SurgeData/
  rm -rf $APP/SurgeData/patches_3rdparty $APP/SurgeData/wavetables_3rdparty
  test -d $APP/SurgeData/patches_factory

  # App icon: drawn here, compiled into the app and named in its Info.plist.
  ICONS=build/Assets.xcassets/AppIcon.appiconset
  mkdir -p $ICONS
  swift tools/icon.swift $ICONS/icon.png
  echo '{"images":[{"filename":"icon.png","idiom":"universal","platform":"ios","size":"1024x1024"}],"info":{"author":"xcode","version":1}}' > $ICONS/Contents.json
  xcrun actool build/Assets.xcassets --compile $APP --platform iphoneos --minimum-deployment-target 16.0 \
    --target-device ipad --app-icon AppIcon --output-partial-info-plist build/icon.plist
  /usr/libexec/PlistBuddy -c "Merge build/icon.plist" $APP/Info.plist

  cat > build/ent.plist <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>com.apple.security.application-groups</key><array><string>group.com.sassy200.vst3host</string></array></dict></plist>
PLIST
  for f in $APP/Frameworks/*.framework; do
    codesign -f -s - $f && continue
    case $f in */VST_*) ;; *) exit 1 ;; esac
    # A "Resources" folder can make codesign reject a flat iOS framework.
    [ -d $f/Resources ] && mv $f/Resources $f/PluginResources
    if codesign -f -s - $f; then
      echo "::warning::$(basename $f): Resources renamed to sign it; the plug-in may not find its resources"
    else
      echo "::warning::$(basename $f): cannot be signed, left out of the IPA"
      rm -rf $f
    fi
  done
  for x in $APP/PlugIns/*.appex; do codesign -f -s - --entitlements build/ent.plist $x; done
  codesign -f -s - --entitlements build/ent.plist $APP

  (cd build/ipa && zip -qry ../../Vst3Host-unsigned.ipa Payload)
  ;;
*)
  echo "usage: $0 setup|collect|smoke|package"; exit 2
  ;;
esac
