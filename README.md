# WleGram (Telegram-iOS + AyuGram patches)

## Codemagic
Группа переменных `telegram` (Secure): `API_ID`, `API_HASH`.
Workflow: `ayugram-ios`. Результат: `WleGram-sideload.ipa` (для Sideloadly/AltStore)
и `WleGram.ipa` (полная версия).

## Если первая сборка не уложилась во время
В логе будет блок `=== ВРЕМЯ ВЫШЛО ===`, сборка помечена успешной без IPA.
Запусти ещё раз: кэш Bazel сохранён, следующий прогон продолжит.

## Установка
Лучше AltStore (умеет App Groups на бесплатном аккаунте). Sideloadly тоже подойдёт.
Если приложение вылетает на запуске, пришли лог/ошибку. Вероятная причина: App Groups.

## Патчи AyuGram
Файлы `*.patch` кладутся в `patches/` и применяются к Telegram-iOS перед сборкой.
