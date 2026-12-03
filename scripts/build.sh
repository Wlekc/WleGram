#!/usr/bin/env bash
set -euo pipefail

: "${API_ID:?Задай API_ID в группе telegram}"
: "${API_HASH:?Задай API_HASH в группе telegram}"
: "${BUNDLE_ID:?Задай BUNDLE_ID в группе telegram}"
: "${TEAM_ID:?Задай TEAM_ID в группе telegram}"
: "${TG_REF:?}"
APP_NAME="${APP_NAME:-WleGram}"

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

# 4.5 Диагностика: откуда берётся ошибка про aps-environment
echo "=== fake-codesigning ==="
ls -la "$SRC/build-system/fake-codesigning" "$SRC/build-system/fake-codesigning/profiles" 2>&1 | head -60 || true
echo "=== aps-environment: где проверяется ==="
F="$(grep -rl 'Could not find a valid aps-environment' "$SRC/build-system" --include='*.py' 2>/dev/null | head -1 || true)"
if [ -n "${F:-}" ]; then
  echo "FILE: $F"
  grep -n -B30 -A5 'Could not find a valid aps-environment' "$F" || true
fi
echo "=== файлы про подпись ==="
find "$SRC/build-system" -maxdepth 3 \( -iname '*codesign*' -o -iname '*provision*' \) 2>/dev/null | head -30 || true
echo "=== опции Make.py build ==="
python3 "$SRC/build-system/Make/Make.py" build --help 2>&1 | head -80 || true
echo "=== README: подпись ==="
grep -n -i -B1 -A3 "codesigning\|fake" "$SRC/README.md" 2>/dev/null | head -60 || true
echo "=== конец диагностики ==="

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
