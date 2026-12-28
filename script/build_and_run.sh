#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-run}"
APP_NAME="QuotAI"
LEGACY_APP_NAME="Codexcator"
PREV_LEGACY_APP_NAME="CodexIndicator"
SCHEME_NAME="QuotAI"
BUNDLE_ID="com.willhsu.QuotAI"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_ROOT="${QUOTAI_BUILD_ROOT:-$ROOT_DIR/build}"
DERIVED_DATA="$BUILD_ROOT/DerivedData"
APP_BUNDLE="$DERIVED_DATA/Build/Products/Debug/$APP_NAME.app"
APP_BINARY="$APP_BUNDLE/Contents/MacOS/$APP_NAME"

# The release cleanup keeps every app whose build number it cannot read, so the
# preview tools carry the version of the checkout they were built from.
project_version_keys() {
  local name value
  for name in MARKETING_VERSION:CFBundleShortVersionString CURRENT_PROJECT_VERSION:CFBundleVersion; do
    value="$(awk -v key="${name%%:*}" '$1 == key { sub(/;$/, "", $3); print $3; exit }' \
      "$ROOT_DIR/QuotAI.xcodeproj/project.pbxproj")"
    [[ -n "$value" ]] || { echo "${name%%:*} not found in the Xcode project" >&2; return 1; }
    printf '  <key>%s</key>\n  <string>%s</string>\n' "${name#*:}" "$value"
  done
}

build_app() {
  xcodebuild \
    -project "$ROOT_DIR/QuotAI.xcodeproj" \
    -scheme "$SCHEME_NAME" \
    -configuration Debug \
    -destination "platform=macOS" \
    -derivedDataPath "$DERIVED_DATA" \
    CODE_SIGNING_ALLOWED=NO \
    build
}

package_release() {
  local distribution_root="$BUILD_ROOT/Distribution"
  local release_derived_data="$BUILD_ROOT/ReleaseDerivedData"
  local built_app="$release_derived_data/Build/Products/Release/$APP_NAME.app"

  # Xcode tracks inputs and signing settings; reuse object files between
  # unsigned CI and local signed candidates. Set QUOTAI_CLEAN_RELEASE=1 for a clean rebuild.
  [[ "${QUOTAI_CLEAN_RELEASE:-0}" != 1 ]] || rm -rf "$release_derived_data"
  mkdir -p "$distribution_root"

  local signing_settings=(CODE_SIGNING_ALLOWED=NO)
  if [[ -n "${QUOTAI_SIGN_IDENTITY:-}" ]]; then
    [[ -n "${QUOTAI_SIGN_TEAM:-}" ]] || { echo "QUOTAI_SIGN_TEAM is required with QUOTAI_SIGN_IDENTITY" >&2; exit 2; }
    signing_settings=(CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=YES CODE_SIGN_STYLE=Manual
      "CODE_SIGN_IDENTITY=$QUOTAI_SIGN_IDENTITY" "DEVELOPMENT_TEAM=$QUOTAI_SIGN_TEAM")
  fi

  xcodebuild \
    -project "$ROOT_DIR/QuotAI.xcodeproj" \
    -scheme "$SCHEME_NAME" \
    -configuration Release \
    -destination "generic/platform=macOS" \
    -derivedDataPath "$release_derived_data" \
    ARCHS="arm64 x86_64" \
    ONLY_ACTIVE_ARCH=NO \
    CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
    "${signing_settings[@]}" \
    build

  local version
  version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$built_app/Contents/Info.plist")"
  local staged_root="$distribution_root/$APP_NAME-$version"
  local staged_app="$staged_root/$APP_NAME.app"
  local zip_path="$distribution_root/$APP_NAME-$version-macos-universal.zip"

  rm -rf "$staged_root"
  rm -f "$zip_path"
  mkdir -p "$staged_root"
  ditto "$built_app" "$staged_app"
  xattr -cr "$staged_app"
  if [[ -z "${QUOTAI_SIGN_IDENTITY:-}" ]]; then
    # Xcode strips copied release frameworks, invalidating upstream resource
    # seals. Re-sign every nested executable inside-out before our bundles.
    local widget_entitlements="$staged_root/widget-adhoc.plist"
    cat > "$widget_entitlements" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>com.apple.security.app-sandbox</key><true/></dict></plist>
PLIST
    local sparkle_version="$staged_app/Contents/Frameworks/Sparkle.framework/Versions/B"
    for nested in "$sparkle_version"/XPCServices/*.xpc "$sparkle_version/Updater.app" "$sparkle_version/Autoupdate"; do
      codesign --force --sign - --timestamp=none "$nested"
    done
    codesign --force --sign - --timestamp=none "$staged_app/Contents/Frameworks/Sparkle.framework"
    codesign --force --sign - --timestamp=none "$staged_app/Contents/Helpers/quotai-claude-statusline"
    codesign --force --sign - --timestamp=none --entitlements "$widget_entitlements" "$staged_app/Contents/PlugIns/QuotAIWidget.appex"
    rm "$widget_entitlements"
    codesign --force --sign - --timestamp=none "$staged_app"
  fi
  python3 "$ROOT_DIR/script/validate_bundle.py" "$staged_app" --universal
  ditto -c -k --norsrc --keepParent "$staged_app" "$zip_path"
  xattr -c "$zip_path"

  echo "ZIP_PATH=$zip_path"
  echo "SHA256=$(shasum -a 256 "$zip_path" | awk '{print $1}')"
}

open_app() {
  /usr/bin/open -n "$APP_BUNDLE"
}

build_preview() {
  local preview_mode="${1:-panel}"
  local settings_tab="${2:-general}"
  local appearance="${3:-system}"
  local preview_provider="${4:-codex}"
  local preview_scenario="${5:-recent}"
  local preview_root="$BUILD_ROOT/DesignPreview"
  local preview_bundle="$preview_root/QuotAIPreview.app"
  local preview_contents="$preview_bundle/Contents"
  local preview_macos="$preview_contents/MacOS"
  local preview_resources="$preview_contents/Resources"
  local preview_binary="$preview_macos/QuotAIPreview"

  case "$preview_mode" in
    panel|settings|history) ;;
    *)
      echo "preview mode must be panel, settings or history" >&2
      exit 2
      ;;
  esac

  case "$settings_tab" in
    general|sources|alerts|about) ;;
    *)
      echo "settings tab must be general, sources, alerts, or about" >&2
      exit 2
      ;;
  esac

  case "$appearance" in
    system|light|dark) ;;
    *)
      echo "appearance must be system, light, or dark" >&2
      exit 2
      ;;
  esac

  rm -rf "$preview_bundle"
  mkdir -p "$preview_macos" "$preview_resources"
  cp -R "$ROOT_DIR/Resources/en.lproj" "$preview_resources/"
  cp -R "$ROOT_DIR/Resources/zh-Hans.lproj" "$preview_resources/"
  cp "$ROOT_DIR/Design/AppMark-master.png" "$preview_resources/"
  cp "$ROOT_DIR/Design/CodexMark-master.png" "$preview_resources/"
  cp "$ROOT_DIR/Design/ClaudeMark-master.png" "$preview_resources/"
  cp "$ROOT_DIR/Assets.xcassets/AntigravityMark.imageset/AntigravityMark.png" "$preview_resources/"
  cp "$ROOT_DIR"/Widgets/ProviderAssets/*.png "$preview_resources/"

  local preview_entrypoints=("$ROOT_DIR"/Preview/*.swift)
  if [[ "$preview_mode" == "history" ]]; then
    preview_entrypoints=("$ROOT_DIR/Tools/QuotaHistoryPreview.swift")
  fi

  xcrun swiftc \
    -parse-as-library \
    -target arm64-apple-macosx14.0 \
    -o "$preview_binary" \
    "$ROOT_DIR"/Core/*.swift \
    "$ROOT_DIR"/Core/Services/*.swift \
    "$ROOT_DIR"/Core/Stores/*.swift \
    "$ROOT_DIR"/Core/Support/*.swift \
    "$ROOT_DIR"/Core/Features/*.swift \
    "$ROOT_DIR"/Core/Widget/*.swift \
    "$ROOT_DIR"/App/Support/*.swift \
    "$ROOT_DIR"/App/Views/*.swift \
    "${preview_entrypoints[@]}" \
    "$ROOT_DIR"/Tools/AntigravityQuotaFixtures.swift \
    "$ROOT_DIR"/Tools/QuotaHistoryFixtures.swift \
    -framework SwiftUI \
    -framework AppKit

  local version_keys
  version_keys="$(project_version_keys)"
  cat >"$preview_contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key>
  <string>QuotAIPreview</string>
  <key>CFBundleIdentifier</key>
  <string>com.willhsu.QuotAI.preview</string>
  <key>CFBundleName</key>
  <string>QuotAI Preview</string>
$version_keys
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleLocalizations</key>
  <array>
    <string>en</string>
    <string>zh-Hans</string>
  </array>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>NSPrincipalClass</key>
  <string>NSApplication</string>
</dict>
</plist>
PLIST

  pkill -x QuotAIPreview >/dev/null 2>&1 || true
  pkill -x CodexcatorPreview >/dev/null 2>&1 || true

  local preview_arguments=()
  if [[ "$preview_mode" == "history" ]]; then
    preview_arguments+=("--evidence=$preview_root/history-frames.json")
    [[ "$appearance" != dark ]] || preview_arguments+=(--dark)
    case "$preview_scenario" in
      empty) preview_arguments+=(--empty) ;;
      dense) preview_arguments+=(--dense) ;;
    esac
  fi
  if [[ "$preview_provider" == "claude" ]]; then
    preview_arguments+=(--claude "--claude-state=$preview_scenario")
  elif [[ "$preview_provider" == "antigravity" ]]; then
    preview_arguments+=(--antigravity "--ag-state=$preview_scenario")
  elif [[ "$preview_provider" != "codex" ]]; then
    echo "native preview provider must be codex, antigravity or claude" >&2
    exit 2
  fi
  if [[ "$preview_mode" == "settings" ]]; then
    preview_arguments+=(--settings --settings-tab "$settings_tab")
  fi
  if [[ "$appearance" == "light" ]]; then
    preview_arguments+=(--appearance light)
  elif [[ "$appearance" == "dark" ]]; then
    preview_arguments+=(--appearance dark)
  fi

  /usr/bin/open -n "$preview_bundle" --args "${preview_arguments[@]}"
}

# Reuse the binary within a single run only. Independent invocations always
# build from the current checkout.
preview_renderer_ready=false
ensure_preview_renderer() {
  if [[ "$preview_renderer_ready" == true ]]; then return; fi
  local bundle="$BUILD_ROOT/qa/RenderDesignPreview.app"
  rm -rf "$bundle"
  build_preview_renderer "$bundle" com.willhsu.QuotAI.renderer
  preview_renderer_ready=true
}

build_preview_renderer() {
  local renderer_bundle="$1"
  local bundle_id="$2"
  local renderer_contents="$renderer_bundle/Contents"
  local renderer_macos="$renderer_contents/MacOS"
  local renderer_resources="$renderer_contents/Resources"
  local renderer="$renderer_macos/RenderDesignPreview"
  mkdir -p "$renderer_macos" "$renderer_resources"
  cp -R "$ROOT_DIR/Resources/en.lproj" "$renderer_resources/"
  cp -R "$ROOT_DIR/Resources/zh-Hans.lproj" "$renderer_resources/"
  cp "$ROOT_DIR/Design/AppMark-master.png" "$renderer_resources/"
  cp "$ROOT_DIR/Design/CodexMark-master.png" "$renderer_resources/"
  cp "$ROOT_DIR/Design/ClaudeMark-master.png" "$renderer_resources/"
  cp "$ROOT_DIR/Assets.xcassets/AntigravityMark.imageset/AntigravityMark.png" "$renderer_resources/"
  cp "$ROOT_DIR"/Widgets/ProviderAssets/*.png "$renderer_resources/"
  xcrun swiftc \
    -parse-as-library \
    -target "$(uname -m)-apple-macosx14.0" \
    -o "$renderer" \
    "$ROOT_DIR"/Core/*.swift \
    "$ROOT_DIR"/Core/Services/*.swift \
    "$ROOT_DIR"/Core/Stores/*.swift \
    "$ROOT_DIR"/Core/Support/*.swift \
    "$ROOT_DIR"/Core/Features/*.swift \
    "$ROOT_DIR"/Core/Widget/*.swift \
    "$ROOT_DIR"/App/Support/*.swift \
    "$ROOT_DIR"/App/Views/*.swift \
    "$ROOT_DIR"/Tools/RenderDesignPreview.swift \
    "$ROOT_DIR"/Tools/AntigravityQuotaFixtures.swift \
    "$ROOT_DIR"/Tools/QuotaHistoryFixtures.swift \
    -framework SwiftUI \
    -framework AppKit

  local version_keys
  version_keys="$(project_version_keys)"
  cat >"$renderer_contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key>
  <string>RenderDesignPreview</string>
  <key>CFBundleIdentifier</key>
  <string>$bundle_id</string>
  <key>CFBundleName</key>
  <string>QuotAI Renderer</string>
$version_keys
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleLocalizations</key>
  <array>
    <string>en</string>
    <string>zh-Hans</string>
  </array>
</dict>
</plist>
PLIST
}

render_token_themes() {
  local renderer="$1" language="$2" output_root="$3"
  local theme appearance output arguments
  mkdir -p "$output_root"
  for theme in ocean emerald violet amber; do
    for appearance in light dark; do
      output="$output_root/token-themes-$theme-$language-$appearance.png"
      arguments=("$output" --token-themes "--token-theme=$theme" -AppleLanguages "($language)")
      if [[ "$appearance" == "dark" ]]; then arguments+=(--dark); fi
      "$renderer" "${arguments[@]}"
      echo "$output"
    done
  done
}

render_preview() {
  local qa_root="$BUILD_ROOT/qa"
  local language="${1:-en}"
  local appearance="${2:-light}"
  local provider="${3:-codex}"
  local scenario="${4:-standard}"
  local renderer_bundle="$qa_root/RenderDesignPreview.app"
  local renderer="$renderer_bundle/Contents/MacOS/RenderDesignPreview"
  local output="$qa_root/implementation-$language-$appearance.png"

  case "$language" in
    en|zh-Hans) ;;
    *)
      echo "language must be en or zh-Hans" >&2
      exit 2
      ;;
  esac

  case "$appearance" in
    light) ;;
    dark) ;;
    *)
      echo "appearance must be light or dark" >&2
      exit 2
      ;;
  esac

  case "$provider" in
    codex) ;;
    antigravity)
      output="$qa_root/implementation-$language-$appearance-antigravity.png"
      ;;
    claude)
      output="$qa_root/implementation-$language-$appearance-claude-$scenario.png"
      ;;
    *)
      echo "provider must be codex, antigravity or claude" >&2
      exit 2
      ;;
  esac

  case "$scenario" in
    argon|argon-denied|argon-unknown|argon-exhausted|argon-shared)
      if [[ "$provider" != "antigravity" ]]; then
        echo "Argon scenarios require Antigravity" >&2
        exit 2
      fi
      output="$qa_root/implementation-$language-$appearance-antigravity-$scenario.png"
      ;;
    signin)
      if [[ "$provider" == codex ]]; then
        echo "signin requires Claude or Antigravity" >&2
        exit 2
      fi
      output="$qa_root/implementation-$language-$appearance-$provider-signin.png"
      ;;
    expired)
      output="$qa_root/implementation-$language-$appearance-$provider-expired.png"
      ;;
    standard|recent|waiting|stale|single|weekly|inactive|timeout|cache-failure)
      if [[ "$scenario" != "standard" && "$provider" != "claude" ]]; then
        echo "report scenarios require Claude" >&2
        exit 2
      fi
      ;;
    sparse|expanded|long-streak)
      if [[ "$provider" != "codex" ]]; then
        echo "$scenario scenario is only available for Codex" >&2
        exit 2
      fi
      output="$qa_root/implementation-$language-$appearance-codex-$scenario.png"
      ;;
    *)
      echo "scenario must be standard, sparse, expanded, long-streak, a Claude report scenario or an Argon scenario" >&2
      exit 2
      ;;
  esac

  ensure_preview_renderer
  local renderer_arguments=("$output")
  [[ "$provider" == "antigravity" ]] && renderer_arguments+=(--antigravity "--ag-state=${scenario/standard/available}")
  [[ "$provider" == "claude" ]] && renderer_arguments+=(--claude "--claude-state=${scenario/standard/recent}")
  [[ "$appearance" == "dark" ]] && renderer_arguments+=(--dark)
  [[ "$scenario" == "sparse" ]] && renderer_arguments+=(--sparse)
  [[ "$provider" == "codex" && "$scenario" == "expired" ]] && renderer_arguments+=(--codex-expired)
  [[ "$scenario" == "expanded" ]] && renderer_arguments+=(--token-expanded)
  [[ "$scenario" == "long-streak" ]] && renderer_arguments+=(--long-streak)
  renderer_arguments+=(-AppleLanguages "($language)")
  "$renderer" "${renderer_arguments[@]}"
  echo "$output"
}

render_settings() {
  local language="${1:-en}"
  local appearance="${2:-light}"
  local provider="${3:-codex}"
  local settings_tab="${4:-general}"
  local qa_root="$BUILD_ROOT/qa"
  local renderer="$qa_root/RenderDesignPreview.app/Contents/MacOS/RenderDesignPreview"
  local output="$qa_root/settings-$language-$appearance.png"

  if [[ "$provider" == "antigravity" ]]; then
    output="$qa_root/settings-$language-$appearance-antigravity.png"
  elif [[ "$provider" == "claude" ]]; then
    output="$qa_root/settings-$language-$appearance-claude.png"
  elif [[ "$provider" != "codex" ]]; then
    echo "provider must be codex, antigravity or claude" >&2
    exit 2
  fi

  local settings_arguments=(--settings "--tab=$settings_tab")
  case "$settings_tab" in
    general|sources|alerts|about) ;;
    *) echo "settings tab must be general, sources, alerts, or about" >&2; exit 2 ;;
  esac
  if [[ "$settings_tab" != "general" ]]; then
    output="${output%.png}-$settings_tab.png"
  fi

  case "$language" in en|zh-Hans) ;; *) echo "invalid language" >&2; exit 2 ;; esac
  case "$appearance" in light|dark) ;; *) echo "invalid appearance" >&2; exit 2 ;; esac
  ensure_preview_renderer
  [[ "$appearance" == "dark" ]] && settings_arguments+=(--dark)
  [[ "$provider" == "antigravity" ]] && settings_arguments+=(--antigravity)
  [[ "$provider" == "claude" ]] && settings_arguments+=(--claude)
  "$renderer" "$output" "${settings_arguments[@]}" -AppleLanguages "($language)"
  echo "$output"
}

stop_running_apps() {
  pkill -x "$APP_NAME" >/dev/null 2>&1 || true
  pkill -x "$LEGACY_APP_NAME" >/dev/null 2>&1 || true
  pkill -x "$PREV_LEGACY_APP_NAME" >/dev/null 2>&1 || true
}

case "$MODE" in
  run)
    stop_running_apps
    build_app
    open_app
    ;;
  --debug|debug)
    stop_running_apps
    build_app
    lldb -- "$APP_BINARY"
    ;;
  --logs|logs)
    stop_running_apps
    build_app
    open_app
    /usr/bin/log stream --info --style compact --predicate "process == \"$APP_NAME\""
    ;;
  --telemetry|telemetry)
    stop_running_apps
    build_app
    open_app
    /usr/bin/log stream --info --style compact --predicate "subsystem == \"$BUNDLE_ID\""
    ;;
  --verify|verify)
    stop_running_apps
    build_app
    open_app
    sleep 2
    pgrep -x "$APP_NAME" >/dev/null
    ;;
  --preview|preview)
    build_preview "${2:-panel}" "${3:-general}" "${4:-system}" "${5:-codex}" "${6:-recent}"
    ;;
  --render-ci)
    render_preview en light codex
    render_preview zh-Hans dark claude recent
    render_preview en light antigravity
    render_preview zh-Hans light claude timeout
    render_preview en dark claude signin
    render_preview zh-Hans dark antigravity signin
    render_preview zh-Hans light claude cache-failure
    render_preview zh-Hans light codex expired
    render_preview en light codex long-streak
    render_preview en dark antigravity expired
    render_preview zh-Hans light claude expired
    render_settings en light codex general
    renderer="$BUILD_ROOT/qa/RenderDesignPreview.app/Contents/MacOS/RenderDesignPreview"
    "$renderer" "$BUILD_ROOT/qa/settings-zh-Hans-dark-manual.png" --settings --tab=sources --manual --dark -AppleLanguages "(zh-Hans)"
    "$renderer" "$BUILD_ROOT/qa/history-zh-Hans-light.png" --history -AppleLanguages "(zh-Hans)"
    render_token_themes "$renderer" en "$BUILD_ROOT/qa"
    ;;
  --render-token-themes)
    language="${2:-en}"
    case "$language" in en|zh-Hans) ;; *) echo "invalid language" >&2; exit 2 ;; esac
    output_root="${3:-$BUILD_ROOT/TokenThemePreview}"
    theme_bundle="$output_root/TokenThemeRenderer.app"
    build_preview_renderer "$theme_bundle" com.willhsu.QuotAI.token-theme-renderer
    render_token_themes "$theme_bundle/Contents/MacOS/RenderDesignPreview" "$language" "$output_root"
    ;;
  --render-preview|render-preview)
    render_preview "${2:-en}" "${3:-light}" "${4:-codex}" "${5:-standard}"
    ;;
  --render-settings|render-settings)
    render_settings "${2:-en}" "${3:-light}" "${4:-codex}" "${5:-general}"
    ;;
  --render-widget)
    render_preview "${2:-en}" "${3:-light}" codex >/dev/null
    widget_args=(--widget)
    [[ "${3:-light}" == dark ]] && widget_args+=(--dark)
    [[ "${4:-small}" == medium ]] && widget_args+=(--widget-medium)
    [[ "${5:-fresh}" == expired ]] && widget_args+=(--widget-expired)
    [[ "${5:-fresh}" == stale ]] && widget_args+=(--widget-stale)
    [[ "${5:-fresh}" == weekly ]] && widget_args+=(--widget-weekly)
    [[ -z "${6:-}" ]] || widget_args+=("--widget-selection=$6")
    widget_output="$BUILD_ROOT/qa/widget-${2:-en}-${3:-light}-${4:-small}-${5:-fresh}${6:+-$6}.png"
    "$BUILD_ROOT/qa/RenderDesignPreview.app/Contents/MacOS/RenderDesignPreview" "$widget_output" "${widget_args[@]}" -AppleLanguages "(${2:-en})"
    echo "$widget_output"
    ;;
  --package-release|package-release)
    package_release
    ;;
  *)
    echo "usage: $0 [run|--debug|--logs|--telemetry|--verify|--preview [panel|settings|history] [general|sources|alerts|about] [system|light|dark]|--render-ci|--render-token-themes [en|zh-Hans] [output]|--render-preview [en|zh-Hans] [light|dark] [codex|antigravity|claude] [standard|sparse|expanded|long-streak|recent|waiting|stale|single|weekly|inactive|expired|signin|timeout|cache-failure]|--render-settings [en|zh-Hans] [light|dark] [codex|antigravity|claude] [general|sources|alerts|about]|--package-release]" >&2
    exit 2
    ;;
esac
