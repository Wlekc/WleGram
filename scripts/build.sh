#!/usr/bin/env bash
set -euo pipefail

: "${API_ID:?Задай API_ID в группе telegram}"
: "${API_HASH:?Задай API_HASH в группе telegram}"
: "${TG_REF:?}"
APP_NAME="${APP_NAME:-WleGram}"

# Фейковые профили из fake-codesigning выписаны на этот Team ID и Bundle ID.
# Make.py берёт только профили, чей application-identifier начинается с
# TEAM_ID.BUNDLE_ID, поэтому значения из Codemagic игнорируем.
# Sideloadly/AltStore при установке сами заменят Bundle ID на уникальный.
BUNDLE_ID="ph.telegra.Telegraph"
TEAM_ID="C67CF9S4VU"
export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 HOMEBREW_NO_ENV_HINTS=1

ROOT="$(pwd)"
SRC="$ROOT/Telegram-iOS"
OUT="$ROOT/build/artifacts"
mkdir -p "$OUT"

brew install bazelisk python@3.11 || true

# 1. Исходники нужного коммита
if [ ! -d "$SRC/.git" ]; then
  git clone https://github.com/TelegramMessenger/Telegram-iOS.git "$SRC"
fi
git -C "$SRC" checkout "$TG_REF"
git -C "$SRC" submodule update --init --recursive

# 2. Конфиг сборки (ключи только из переменных окружения)
cat > "$ROOT/build-config.json" <<JSON
{
  "bundle_id": "$BUNDLE_ID",
  "api_id": "$API_ID",
  "api_hash": "$API_HASH",
  "team_id": "$TEAM_ID",
  "app_center_id": "0",
  "is_internal_build": "false",
  "is_appstore_build": "false",
  "appstore_id": "0",
  "app_specific_url_scheme": "tg",
  "premium_iap_product_id": "",
  "enable_siri": false,
  "enable_icloud": false
}
JSON

# 3. Название на иконке
find "$SRC/Telegram" -name 'InfoPlist.strings' -print0 | while IFS= read -r -d '' f; do
  sed -i '' -E "s/(CFBundleDisplayName\"? *= *\")[^\"]*(\")/\1${APP_NAME}\2/; s/(CFBundleName\"? *= *\")[^\"]*(\")/\1${APP_NAME}\2/" "$f" 2>/dev/null || true
done

# 4. Патчи AyuGram
if ls "$ROOT"/patches/*.patch >/dev/null 2>&1; then
  for p in "$ROOT"/patches/*.patch; do
    echo "Applying $p"
    git -C "$SRC" apply "$p"
  done
fi

# 5. Сборка
cd "$SRC"
python3 build-system/Make/Make.py \
  --cacheDir="$HOME/telegram-bazel-cache" \
  build \
  --configurationPath="$ROOT/build-config.json" \
  --codesigningInformationPath="$SRC/build-system/fake-codesigning" \
  --buildNumber=100001 \
  --configuration=release_arm64 2>&1 | tee "$OUT/build.log"

IPA="$(find "$SRC/bazel-bin" -name 'Telegram.ipa' | head -n 1)"
cp "$IPA" "$OUT/WleGram.ipa"

# 6. Версия для sideload: без расширений (PlugIns/Watch),
#    чтобы бесплатный Apple ID не упирался в лимит App ID
TMP="$(mktemp -d)"
unzip -q "$OUT/WleGram.ipa" -d "$TMP"
APP="$(find "$TMP/Payload" -maxdepth 1 -name '*.app' | head -n 1)"
rm -rf "$APP/PlugIns" "$APP/Watch"
(cd "$TMP" && zip -qry "$OUT/WleGram-sideload.ipa" Payload)

echo "Done:"
ls -la "$OUT"
