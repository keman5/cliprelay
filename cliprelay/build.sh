#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
usage() {
  cat <<'EOF'
Usage: scripts/build.sh [--mac-only | --simulator | --device <UDID>]
       scripts/build.sh --app-store <ios|macos>
       scripts/build.sh --storage-qa
       scripts/build.sh --network-qa [--hub-history]
       scripts/build.sh --sync-qa [--local-only | --duplex-only]
       scripts/build.sh --ios-build-qa

The default builds ClipRelay and replaces /Applications/ClipRelay.app.
--simulator also builds and installs ClipRelay on the QA simulator.
--app-store creates a Release archive and exports a local IPA or PKG.
EOF
}

device=
mode=${1:-}
case "$mode" in
  -h|--help)
    usage
    exit 0
    ;;
  --app-store)
    if [[ $# != 2 ]]; then
      usage >&2
      exit 2
    fi
    case "$2" in
      ios) scheme=ClipRelayPhone; destination=generic/platform=iOS; extension=ipa ;;
      macos) scheme=ClipRelayMac; destination=generic/platform=macOS; extension=pkg ;;
      *) usage >&2; exit 2 ;;
    esac
    ;;
  --device)
    if [[ $# != 2 || -z "$2" || "$2" == -* ]]; then
      usage >&2
      exit 2
    fi
    device=$2
    ;;
  --network-qa)
    if [[ $# -gt 2 || ( $# -eq 2 && "${2:-}" != --hub-history ) ]]; then
      usage >&2
      exit 2
    fi
    ;;
  --sync-qa)
    if [[ $# -gt 2 || ( $# -eq 2 && "${2:-}" != --local-only && "${2:-}" != --duplex-only ) ]]; then
      usage >&2
      exit 2
    fi
    ;;
  ''|--mac-only|--simulator|--prepare|--storage-qa|--ios-build-qa|--mac-view-qa|--keyboard-setup-qa|--history-ui-qa|--safari-link-qa)
    ;;
  *)
    usage >&2
    exit 2
    ;;
esac

# Xcode project generation, the QA simulator and the installed app are shared.
lock_dir="$HOME/Library/Caches/ClipRelayBuild"
mkdir -p "$lock_dir"
exec 9<>"$lock_dir/native-build.lock"
/usr/bin/lockf 9

build_root="${CLIPRELAY_BUILD_ROOT:-$lock_dir}"
mkdir -p "$build_root"
build_root=$(cd "$build_root" && pwd -P)
if command -v go >/dev/null; then
  export GOCACHE="${GOCACHE:-$build_root/go-build}"
  go clean -cache
fi
if [[ "${1:-}" == --keyboard-setup-qa ]]; then
  qa_dir=$(mktemp -d)
  trap 'rm -rf "$qa_dir"' EXIT
  swiftc Shared/KeyboardSetupCheck.swift scripts/keyboard-setup-qa.swift -o "$qa_dir/check"
  "$qa_dir/check"
  exit
fi
if [[ ! -s Keyboard/pinyin.json || scripts/make-pinyin.swift -nt Keyboard/pinyin.json ]]; then
  swift scripts/make-pinyin.swift Keyboard/pinyin.json
fi
xcodegen generate
if [[ "${1:-}" == --prepare ]]; then exit 0; fi

build_number=$(date -u +%y%m%d%H%M%S)

if [[ "$mode" == --app-store ]]; then
  mkdir -p "$build_root/app-store/$2"
  release_root=$(cd "$build_root/app-store/$2" && pwd -P)
  release_dir="$release_root/$build_number"
  mkdir "$release_dir"
  archive="$release_dir/ClipRelay.xcarchive"
  export_dir="$release_dir/export"
  export_options="$release_dir/ExportOptions.plist"

  cat > "$export_options" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key>
  <string>app-store-connect</string>
  <key>destination</key>
  <string>export</string>
  <key>manageAppVersionAndBuildNumber</key>
  <false/>
</dict>
</plist>
EOF

  xcodebuild -quiet -project ClipRelay.xcodeproj -scheme "$scheme" -configuration Release \
    -destination "$destination" -derivedDataPath "$release_root/DerivedData" \
    -archivePath "$archive" CURRENT_PROJECT_VERSION="$build_number" archive
  xcodebuild -quiet -exportArchive -archivePath "$archive" \
    -exportPath "$export_dir" -exportOptionsPlist "$export_options"

  shopt -s nullglob
  packages=("$export_dir"/*."$extension")
  if [[ ${#packages[@]} -eq 0 ]]; then
    printf 'No .%s was exported to %s\n' "$extension" "$export_dir" >&2
    exit 1
  fi
  printf 'Archive: %s\n' "$archive"
  printf 'Package: %s\n' "${packages[@]}"
  exit
fi

if [[ "$mode" == --simulator || "$mode" == --history-ui-qa || "$mode" == --safari-link-qa || "$mode" == --sync-qa ]]; then
  sim="${CLIPRELAY_SIM:-$(xcrun simctl list devices available -j | node -e 'let s="";process.stdin.on("data",v=>s+=v).on("end",()=>console.log(Object.values(JSON.parse(s).devices).flat().find(d=>d.name==="ClipRelay-QA")?.udid||""))')}"
  if [[ -z "$sim" ]]; then
    runtime=$(xcrun simctl list runtimes -j | node -e '
      const { runtimes } = JSON.parse(require("fs").readFileSync(0,"utf8"));
      const runtime = runtimes.filter(r => r.isAvailable && r.identifier.startsWith("com.apple.CoreSimulator.SimRuntime.iOS-"))
        .sort((a,b) => b.version.localeCompare(a.version,"en",{numeric:true}))[0];
      if (!runtime) process.exit(1);
      console.log(runtime.identifier);
    ')
    sim=$(xcrun simctl create ClipRelay-QA com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro "$runtime")
  fi
  if ! xcrun simctl list devices booted | grep -F "$sim" >/dev/null; then xcrun simctl boot "$sim"; fi
fi
build_target() {
  local platform=$1 scheme=$2 destination=$3
  shift 3
  local data_path="$build_root/$platform"
  rm -rf "$data_path/Build/Products"
  xcodebuild -quiet -project ClipRelay.xcodeproj -scheme "$scheme" -configuration Debug \
    -destination "$destination" -derivedDataPath "$data_path" \
    SYMROOT="$data_path/Build/Products" OBJROOT="$data_path/Build/Intermediates.noindex" \
    CURRENT_PROJECT_VERSION="$build_number" "$@" build
}

install_simulator_app() {
  local simulator_id=$1
  xcrun simctl bootstatus "$simulator_id" -b
  xcrun simctl install "$simulator_id" "$build_root/ios/Build/Products/Debug-iphonesimulator/ClipRelay.app"
  echo "Installed ClipRelay $build_number on simulator $simulator_id"
}

if [[ "${1:-}" == --history-ui-qa || "${1:-}" == --safari-link-qa ]]; then
  qa_mode=$1
  shift
  if [[ "$qa_mode" == --safari-link-qa ]]; then
    fixture=$(mktemp -d)
    node -e '
      const fs = require("node:fs");
      const server = require("node:http").createServer((_, response) => {
        response.setHeader("Content-Type", "text/html; charset=utf-8");
        response.end(`<!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
          <title>ClipRelay QA</title><p style="padding:40px"><a href="?copied=link#history">ClipRelay test link</a></p>`);
      });
      server.listen(0, "127.0.0.1", () => fs.writeFileSync(process.argv[1], `http://127.0.0.1:${server.address().port}/`));
    ' "$fixture/url" &
    fixture_server=$!
    trap 'kill "$fixture_server" 2>/dev/null || true; wait "$fixture_server" 2>/dev/null || true; rm -rf "$fixture"' EXIT
    for _ in {1..50}; do
      [[ -s "$fixture/url" ]] && break
      sleep .1
    done
    export TEST_RUNNER_CLIPRELAY_SAFARI_URL="$(cat "$fixture/url")"
    if [[ $# == 0 ]]; then
      set -- -only-testing:ClipRelayHistoryUITests/HistoryUITests/testSafariCopyAddress \
        -only-testing:ClipRelayHistoryUITests/HistoryUITests/testSafariCopyLink
    fi
  else
    if [[ $# == 0 ]]; then
      set -- -skip-testing:ClipRelayHistoryUITests/HistoryUITests/testKeyboardCapturesCopiedURL
    fi
    set -- -skip-testing:ClipRelayHistoryUITests/HistoryUITests/testSafariCopyAddress \
      -skip-testing:ClipRelayHistoryUITests/HistoryUITests/testSafariCopyLink "$@"
  fi
  xcodebuild -quiet -project ClipRelay.xcodeproj -scheme ClipRelayPhone -configuration Debug \
    -destination "id=$sim" -derivedDataPath "$build_root/ios" \
    SYMROOT="$build_root/ios/Build/Products" OBJROOT="$build_root/ios/Build/Intermediates.noindex" \
    CURRENT_PROJECT_VERSION="$build_number" -parallel-testing-enabled NO "$@" test
  exit
fi
if [[ "$mode" == --ios-build-qa ]]; then
  build_target ios-build-qa ClipRelayPhone 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO
  phone_app="$build_root/ios-build-qa/Build/Products/Debug-iphonesimulator/ClipRelay.app"
  app_group=$(/usr/bin/plutil -extract ClipRelayAppGroup raw "$phone_app/Info.plist")
  bonjour_service=$(/usr/bin/plutil -extract ClipRelayBonjourService raw "$phone_app/Info.plist")
  if [[ "$app_group" != group.* || "$bonjour_service" != _*._tcp ||
        "$(/usr/bin/plutil -extract NSBonjourServices.0 raw "$phone_app/Info.plist")" != "$bonjour_service" ]]; then
    echo "iOS app bundle has inconsistent App Group or Bonjour configuration" >&2
    exit 1
  fi
  for extension_name in ClipRelayKeyboard ClipRelayShare; do
    extension_plist="$phone_app/PlugIns/$extension_name.appex/Info.plist"
    if [[ "$(/usr/bin/plutil -extract ClipRelayAppGroup raw "$extension_plist")" != "$app_group" ||
          "$(/usr/bin/plutil -extract ClipRelayBonjourService raw "$extension_plist")" != "$bonjour_service" ]]; then
      echo "$extension_name bundle configuration differs from the iOS app" >&2
      exit 1
    fi
  done
  echo "PASS iOS app, keyboard and share targets built with matching App Group and Bonjour settings"
  exit
fi
if [[ "$mode" == --storage-qa || "$mode" == --network-qa || "$mode" == --sync-qa ]]; then
  build_target mac-qa ClipRelayMac 'platform=macOS' CODE_SIGNING_ALLOWED=NO
  qa_mac_binary="$build_root/mac-qa/Build/Products/Debug/ClipRelay.app/Contents/MacOS/ClipRelay"
  if [[ "$mode" == --sync-qa ]]; then
    build_target ios ClipRelayPhone "id=$sim"
    install_simulator_app "$sim"
    export CLIPRELAY_SIM="$sim" CLIPRELAY_QA_MAC_BINARY="$qa_mac_binary"
    if [[ $# -eq 2 ]]; then
      exec node scripts/verify.mjs "$2"
    fi
    node scripts/verify.mjs --local-only
    exec node scripts/verify.mjs --duplex-only
  fi
  if [[ "$mode" == --network-qa && "${2:-}" == --hub-history ]]; then
    set -- "$@" -mac.lanDiscovery NO
  fi
  exec "$qa_mac_binary" "$@"
fi
build_target mac ClipRelayMac 'platform=macOS' CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY='Apple Development'
app="$build_root/mac/Build/Products/Debug/ClipRelay.app"
codesign --verify --deep --strict "$app"
if [[ "${1:-}" == --mac-view-qa ]]; then
  exec "$app/Contents/MacOS/ClipRelay" --view-qa
fi
if [[ "$mode" == --simulator ]]; then
  build_target ios ClipRelayPhone "id=$sim"
fi
target=/Applications/ClipRelay.app
if [[ -d "$target" ]]; then
  [[ "$(defaults read "$target/Contents/Info" CFBundleIdentifier)" == cc.macseek.cliprelay.mac ]] || exit 1
  installed_team=$(codesign -dvv "$target" 2>&1 | sed -n 's/^TeamIdentifier=//p')
  built_team=$(codesign -dvv "$app" 2>&1 | sed -n 's/^TeamIdentifier=//p')
  installed_signer=$(codesign -dvv "$target" 2>&1 | sed -n 's/^Authority=//p' | head -1)
  built_signer=$(codesign -dvv "$app" 2>&1 | sed -n 's/^Authority=//p' | head -1)
  [[ -n "$installed_team" && "$installed_team" == "$built_team" && -n "$installed_signer" && "$installed_signer" == "$built_signer" ]] || { echo 'Signing identity changed; installation stopped.' >&2; exit 1; }
fi
stage=$(mktemp -d /Applications/.cliprelay-install.XXXXXX)
trap 'rm -rf "$stage"' EXIT
ditto "$app" "$stage/ClipRelay.app"
if [[ -d "$target" ]]; then mv "$target" "$stage/previous.app"; fi
if ! mv "$stage/ClipRelay.app" "$target"; then [[ ! -d "$stage/previous.app" ]] || mv "$stage/previous.app" "$target"; exit 1; fi
if [[ -d .artifacts ]]; then rm -rf .artifacts; fi
echo "Installed ClipRelay $build_number on Mac"
if [[ -n "$device" ]]; then
  build_target ios ClipRelayPhone "id=$device" -allowProvisioningUpdates
  phone_app="$build_root/ios/Build/Products/Debug-iphoneos/ClipRelay.app"
  codesign --verify --deep --strict "$phone_app"
  xcrun devicectl device install app --device "$device" "$phone_app"
elif [[ "$mode" == --simulator ]]; then
  install_simulator_app "$sim"
fi
