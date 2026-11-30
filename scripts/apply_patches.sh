#!/usr/bin/env bash
# Применяет все patches/*.patch к клону Telegram-iOS.
# Использование: apply_patches.sh <путь к Telegram-iOS> <путь к patches>
set -euo pipefail

TG_DIR="${1:?Укажи путь к Telegram-iOS}"
PATCH_DIR="${2:?Укажи путь к папке patches}"

cd "$TG_DIR"

shopt -s nullglob
patches=("$PATCH_DIR"/*.patch)

if [ ${#patches[@]} -eq 0 ]; then
  echo "Патчей нет, собираю чистый Telegram-iOS"
  exit 0
fi

# Сначала проверяем все патчи, чтобы упасть сразу и с понятной ошибкой.
for p in "${patches[@]}"; do
  echo "Проверяю $(basename "$p")"
  if ! git apply --check "$p"; then
    echo "ОШИБКА: патч $(basename "$p") не применяется к $(git rev-parse --short HEAD)."
    echo "Зафиксируй TG_REF на коммите, для которого патч был написан."
    exit 1
  fi
done

for p in "${patches[@]}"; do
  echo "Применяю $(basename "$p")"
  git apply "$p"
done

echo "Применено патчей: ${#patches[@]}"
