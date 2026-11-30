#!/usr/bin/env bash
# Сборка Telegram-iOS с патчами AyuGram.
# Запускается из корня этого репозитория (Codemagic делает это сам).
set -euo pipefail

: "${API_ID:?Не задан API_ID}"
: "${API_HASH:?Не задан API_HASH}"
: "${BUNDLE_ID:?Не задан BUNDLE_ID}"
: "${TEAM_ID:?Не задан TEAM_ID}"

TG_REF="${TG_REF:-master}"
REPO_ROOT="$(pwd)"
WORK="$REPO_ROOT/work"
OUT="$REPO_ROOT/build/artifacts"
mkdir -p "$OUT"
rm -rf "$WORK"
mkdir -p "$WORK"

echo "==> Клонирую Telegram-iOS ($TG_REF)"
git clone --recursive -j8 https://github.com/TelegramMessenger/Telegram-iOS.git "$WORK/Telegram-iOS"
cd "$WORK/Telegram-iOS"
git checkout "$TG_REF"
git submodule update --init --recursive

echo "==> Применяю патчи"
bash "$REPO_ROOT/scripts/apply_patches.sh" "$PWD" "$REPO_ROOT/patches"

echo "==> Готовлю конфиг сборки"
# Берём шаблон из самого репозитория, чтобы набор полей всегда совпадал с версией Telegram-iOS.
python3 - <<'PY'
import json, os
src = "build-system/template_minimal_development_configuration.json"
cfg = json.load(open(src))
overrides = {
    "api_id": os.environ["API_ID"],
    "api_hash": os.environ["API_HASH"],
    "bundle_id": os.environ["BUNDLE_ID"],
    "team_id": os.environ["TEAM_ID"],
}
for k, v in overrides.items():
    if k not in cfg:
        print(f"ВНИМАНИЕ: в шаблоне нет поля {k}, добавляю")
    cfg[k] = v
json.dump(cfg, open("build-system/ayu-config.json", "w"), indent=2)
print("Конфиг записан: build-system/ayu-config.json")
PY

BUILD_NUMBER_VALUE=$((100000 + ${BUILD_NUMBER:-1}))

echo "==> Собираю IPA (подпись-заглушка, переподписывается при установке)"
set +e
python3 build-system/Make/Make.py \
  --overrideXcodeVersion \
  --cacheDir="$HOME/telegram-bazel-cache" \
  build \
  --configurationPath=build-system/ayu-config.json \
  --codesigningInformationPath=build-system/fake-codesigning \
  --buildNumber="$BUILD_NUMBER_VALUE" \
  --configuration=release_arm64 2>&1 | tee "$OUT/build.log"
STATUS=${PIPESTATUS[0]}
set -e

echo "==> Ищу IPA"
find . -name "*.ipa" -not -path "./third-party/*" -exec cp -v {} "$OUT/" \; || true

if [ "$STATUS" -ne 0 ]; then
  echo "Сборка завершилась с ошибкой (код $STATUS). Лог: build/artifacts/build.log"
  exit "$STATUS"
fi

ls -lh "$OUT"
