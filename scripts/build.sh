#!/usr/bin/env bash
set -euo pipefail

: "${API_ID:?Задай API_ID в группе telegram}"
: "${API_HASH:?Задай API_HASH в группе telegram}"
: "${TG_REF:?Не задан TG_REF в codemagic.yaml}"
APP_NAME="${APP_NAME:-WleGram}"
# Репозиторий-основа. Чтобы взять форк (например Swiftgram), поменяй TG_REPO и TG_REF.
TG_REPO="${TG_REPO:-https://github.com/TelegramMessenger/Telegram-iOS.git}"
# Сколько секунд даём самой сборке. Лимит Codemagic 120 минут, часть уходит
# на подготовку и выгрузку кэша, поэтому по умолчанию 90 минут.
BUILD_LIMIT="${BUILD_LIMIT:-5400}"
# release_arm64 (медленнее, оптимизированный) или debug_arm64 (заметно быстрее, но тяжелее и медленнее в работе)
BUILD_CONFIG="${BUILD_CONFIG:-release_arm64}"

# Фейковые профили из fake-codesigning выписаны на этот Team ID и Bundle ID.
# Make.py берёт только профили, чей application-identifier начинается с
# TEAM_ID.BUNDLE_ID, поэтому значения из Codemagic игнорируем.
# Sideloadly/AltStore при установке сами заменят Bundle ID на уникальный.
BUNDLE_ID="ph.telegra.Telegraph"
TEAM_ID="C67CF9S4VU"

ROOT="$(pwd)"
SRC="$ROOT/Telegram-iOS"
OUT="$ROOT/build/artifacts"
CACHE_DIR="$HOME/telegram-bazel-cache"
mkdir -p "$OUT" "$CACHE_DIR"

echo "=== окружение ==="
xcodebuild -version || true
echo "cpu: $(sysctl -n hw.ncpu 2>/dev/null || echo ?), ram bytes: $(sysctl -n hw.memsize 2>/dev/null || echo ?)"
df -h / | tail -1 || true
python3 --version || true
echo "bazel disk cache: $(du -sh "$CACHE_DIR" 2>/dev/null | cut -f1 || echo 0)"

# --- Metal-тулчейн (в новых Xcode ставится отдельно) ---
metal_ok() { xcrun metal --version >/dev/null 2>&1; }
if ! metal_ok; then
  for i in 1 2 3; do
    echo "Загружаю Metal Toolchain (попытка $i)"
    if xcodebuild -downloadComponent MetalToolchain; then break; fi
    sleep 15
  done
fi
if metal_ok; then echo "Metal OK"; else echo "WARNING: Metal toolchain не найден, сборка может упасть на .metal"; fi

# --- 1. Исходники нужного коммита ---
if [ ! -d "$SRC/.git" ]; then
  git clone "$TG_REPO" "$SRC"
fi
git -C "$SRC" checkout "$TG_REF"
git -C "$SRC" submodule update --init --recursive

# --- 2. Конфиг сборки (ключи только из переменных окружения) ---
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

# --- 3. Название на иконке ---
# Правим и InfoPlist.strings (любая кодировка), и основной Info.plist.
APP_NAME="$APP_NAME" python3 - "$SRC/Telegram" <<'PY_NAME'
import os, re, sys
root = sys.argv[1]
name = os.environ["APP_NAME"]
pat = re.compile(r'("?(?:CFBundleDisplayName|CFBundleName)"?\s*=\s*")[^"]*(")')
changed = 0
for dp, _, fs in os.walk(root):
    for f in fs:
        if f != "InfoPlist.strings":
            continue
        p = os.path.join(dp, f)
        raw = open(p, "rb").read()
        enc = "utf-16" if raw[:2] in (b"\xff\xfe", b"\xfe\xff") else "utf-8"
        try:
            txt = raw.decode(enc)
        except Exception:
            continue
        new = pat.sub(lambda m: m.group(1) + name + m.group(2), txt)
        if new != txt:
            open(p, "wb").write(new.encode(enc))
            changed += 1
print("InfoPlist.strings изменено:", changed)
PY_NAME
for PL in "$SRC/Telegram/Telegram-iOS/Info.plist"; do
  if [ -f "$PL" ]; then
    plutil -replace CFBundleDisplayName -string "$APP_NAME" "$PL" || true
    plutil -replace CFBundleName -string "$APP_NAME" "$PL" || true
  fi
done

# --- 4. Патчи AyuGram ---
if ls "$ROOT"/patches/*.patch >/dev/null 2>&1; then
  for p in "$ROOT"/patches/*.patch; do
    echo "Applying $p"
    git -C "$SRC" apply "$p"
  done
fi

# --- 4.5 Продлеваем срок действия фейковых профилей ---
# rules_apple отказывается собирать с просроченным профилем (ExpirationDate в прошлом).
CODESIGN_DIR="$SRC/build-system/fake-codesigning"
if python3 "$ROOT/scripts/refresh_profiles.py" "$SRC/build-system/fake-codesigning" "$ROOT/fake-codesigning-fresh"; then
  CODESIGN_DIR="$ROOT/fake-codesigning-fresh"
else
  echo "WARNING: не удалось продлить профили, использую оригинальные (может упасть из-за срока действия)"
fi

# --- 4.6 Импорт фейковых сертификатов в keychain (как в официальном CI Telegram) ---
if [ -f "$SRC/build-system/Make/ImportCertificates.py" ]; then
  (cd "$SRC" && python3 build-system/Make/ImportCertificates.py --path "$CODESIGN_DIR/certs") \
    || echo "WARNING: не удалось импортировать сертификаты, подпись может упасть"
else
  echo "ImportCertificates.py не найден, пропускаю"
fi

# --- 5. Сборка (с ограничением по времени) ---
cd "$SRC"
set +e
perl -e 'alarm shift; exec @ARGV' "$BUILD_LIMIT" \
  python3 build-system/Make/Make.py \
    --cacheDir="$CACHE_DIR" \
    build \
    --configurationPath="$ROOT/build-config.json" \
    --codesigningInformationPath="$CODESIGN_DIR" \
    --buildNumber=100001 \
    --configuration="$BUILD_CONFIG" 2>&1 | tee "$OUT/build.log"
STATUS=${PIPESTATUS[0]}
set -e

BAZEL_BIN="$(ls "$SRC"/build-input/bazel-* 2>/dev/null | head -n 1 || true)"

if [ "$STATUS" -eq 142 ]; then
  echo ""
  echo "=== ВРЕМЯ ВЫШЛО ==="
  echo "Сборка не уложилась в $BUILD_LIMIT секунд (конфигурация $BUILD_CONFIG)."
  echo "Размер кэша Bazel сейчас: $(du -sh "$CACHE_DIR" 2>/dev/null | cut -f1)"
  echo "Кэш должен сохраниться: запусти сборку ещё раз,"
  echo "следующий прогон продолжит с того места, где остановился этот."
  if [ -n "$BAZEL_BIN" ]; then "$BAZEL_BIN" shutdown || true; fi
  exit 0   # намеренно 0, чтобы Codemagic сохранил кэш
fi

if [ "$STATUS" -ne 0 ]; then
  echo ""
  echo "=== СБОРКА УПАЛА (код $STATUS). Строки с ошибками: ==="
  grep -n "ERROR\|error:" "$OUT/build.log" | tail -n 25 || true
  exit "$STATUS"
fi

# --- 6. Ищем IPA ---
IPA="$(find -L "$SRC/bazel-bin" -maxdepth 4 -name 'Telegram.ipa' 2>/dev/null | head -n 1 || true)"
if [ -z "$IPA" ]; then
  IPA="$(find "$HOME/Library/Caches/bazel" -name 'Telegram.ipa' 2>/dev/null | head -n 1 || true)"
fi
if [ -z "$IPA" ]; then
  echo "ОШИБКА: сборка прошла, но Telegram.ipa не найден"
  exit 1
fi
cp "$IPA" "$OUT/WleGram.ipa"

# --- 7. Версия для sideload: без расширений (PlugIns/Watch) ---
TMP="$(mktemp -d)"
unzip -q "$OUT/WleGram.ipa" -d "$TMP"
APP="$(find "$TMP/Payload" -maxdepth 1 -name '*.app' | head -n 1)"
rm -rf "$APP/PlugIns" "$APP/Watch"
(cd "$TMP" && zip -qry "$OUT/WleGram-sideload.ipa" Payload)

echo "Готово:"
ls -la "$OUT"
