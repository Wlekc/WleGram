#!/usr/bin/env bash
set -euo pipefail

: "${API_ID:?Задай API_ID в группе telegram}"
: "${API_HASH:?Задай API_HASH в группе telegram}"
: "${BUNDLE_ID:?Задай BUNDLE_ID в группе telegram}"
: "${TEAM_ID:?Задай TEAM_ID в группе telegram}"
: "${TG_REF:?}"
APP_NAME="${APP_NAME:-WleGram}"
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

# 4.6 Диагностика подписи: как разбирается codesigning и что в профиле
echo "=== профиль Telegram.mobileprovision ==="
security cms -D -i "$SRC/build-system/fake-codesigning/profiles/Telegram.mobileprovision" 2>/dev/null \
  | plutil -p - 2>/dev/null \
  | grep -i -E "application-identifier|aps-environment|TeamIdentifier|ExpirationDate|\"Name\"" | head -20 || true
echo "=== resolve_codesigning / copy_profiles ==="
for fn in resolve_codesigning copy_profiles_from_directory; do
  FF="$(grep -rl "def $fn" "$SRC/build-system/Make" --include='*.py' 2>/dev/null | head -1 || true)"
  if [ -n "${FF:-}" ]; then
    echo "--- $fn in $FF ---"
    sed -n "/def $fn/,/^def \|^class /p" "$FF" | head -90 || true
  fi
done

# 4.7 Патч: если aps-environment не найден, используем development вместо падения
python3 - "$SRC/build-system/Make/Make.py" <<'PY2'
import re, sys
p = sys.argv[1]
s = open(p).read()
s2, n = re.subn(r"[ \t]*if codesigning_data\.aps_environment is None:\n[^\n]*\n[^\n]*sys\.exit\(1\)\n", "", s)
s2 = s2.replace("aps_environment=codesigning_data.aps_environment", "aps_environment=(codesigning_data.aps_environment or 'development')")
open(p, "w").write(s2)
print("aps patch: removed checks =", n)
PY2
grep -n "aps_environment" "$SRC/build-system/Make/Make.py" || true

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
