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
  # Installers too large to commit are attached to GitHub releases. Every published one is read, not just
  # the latest: publishing a newer release would otherwise drop the installers on the older ones.
  tags=$(gh api 'repos/{owner}/{repo}/releases?per_page=100' --jq '.[] | select(.draft | not) | .tag_name') ||
    echo "::warning::could not list the releases"
  for tag in $tags; do
    gh release download "$tag" --dir BundledPlugins --clobber --pattern '*.dmg' --pattern '*.pkg' --pattern '*.zip' ||
      echo "::warning::no installers downloaded from release $tag"
  done
  python3 tools/collect.py collect
  # Pianoteq is left out: the copy on the release is not signed by its maker and carries an added library.
  # Delete it before anything loads it.
  rm -rf build/collected/*/Pianoteq*.vst3
  python3 - <<'PY'
import json, pathlib
f = pathlib.Path("build/collected/manifest.json")
f.write_text(json.dumps([p for p in json.loads(f.read_text()) if "pianoteq" not in p["key"].lower()], indent=1))
PY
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
  # OTT only starts if the patcher renamed its folder call to the shim's.
  [ ! -f build/plugins/OTT ] || grep -qa _SHURLCreateFromFSRef build/plugins/OTT ||
    echo "::warning::OTT: the folder call was not redirected to the shim"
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

  # What the plug-ins' own installers would put in Application Support (see Native/HostAudioUnit.mm).
  if [ -d build/support ]; then
    mkdir -p $APP/SupportData
    cp -R build/support/. $APP/SupportData/
    du -sh $APP/SupportData
  else
    echo "::warning::VOCALETTE's voice models were not found in its download"
  fi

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

  # Two IPAs: the everyday one, and one with VOCALETTE, whose voice models are most of the download.
  seal() {
    codesign -f -s - --entitlements build/ent.plist $APP
    rm -f "$1"
    (cd build/ipa && zip -qry "../../$1" Payload)
    ls -l "$1" | awk '{printf "%s: %.0f MB\n", $NF, $5 / 1048576}'
  }
  rm -f Vst3Host-with-VOCALETTE.ipa
  if ls -d $APP/Frameworks/VST_*VOCALETTE*.framework >/dev/null 2>&1; then
    seal Vst3Host-with-VOCALETTE.ipa
    rm -rf $APP/Frameworks/VST_*VOCALETTE*.framework "$APP/SupportData/13x Audio/VOCALETTE"
  else
    echo "::warning::VOCALETTE is missing from this build"
  fi
  seal Vst3Host-unsigned.ipa
  echo "Largest parts of the everyday IPA (MB, before compression):"
  du -sm $APP/Frameworks/* $APP/SurgeData $APP/PlugIns | sort -rn | head -20
  ;;
*)
  echo "usage: $0 setup|collect|smoke|package"; exit 2
  ;;
esac
