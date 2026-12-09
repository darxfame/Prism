# Публикация Prism

GitHub Actions собирает тестовый архив для Apple Silicon при изменениях в main и pull request. Подписанный выпуск создаётся по тегу vX.Y.Z после проверки сборки, подписи Developer ID, нотарификации и проверки Gatekeeper. Пока реквизиты подписи не настроены, доступны тестовые артефакты Actions.

## Идентичность приложения

Имя приложения Prism. Идентификатор local.readwrite.markdown сохранён от Read & Write, чтобы обновления использовали те же настройки и системные привязки. Для публичных выпусков используйте Developer ID Application одной Apple-команды. Сохраните исходный идентификатор при выпуске новых версий. При смене сертификата проверьте требование подписи в старой и новой сборках командой codesign -dr -.

## Локальный подписанный выпуск

Установите Xcode. Импортируйте Developer ID Application в Keychain и настройте профиль через `xcrun notarytool store-credentials`. Скрипт загрузит Temurin для текущей архитектуры и проверит SHA-256 по `Tools/vendor-versions.env`.

    export PRISM_SIGN_IDENTITY='Developer ID Application: имя разработчика (идентификатор команды)'
    export PRISM_NOTARY_PROFILE='prism'
    make release VERSION=0.2.0

Скрипт проверит PlantUML перед упаковкой, подпишет все Mach-O в Java и затем приложение с hardened runtime. После нотарификации он прикрепит и проверит билет, проверит Gatekeeper и сохранит `Prism-macOS-arm64.zip` вместе с `Prism-macOS-arm64.zip.sha256` в `.build/release-arm64/`.

## Выпуск из GitHub Actions

Добавьте репозиторию следующие секреты в **Settings → Secrets and variables → Actions**.

| Секрет | Содержимое |
| --- | --- |
| PRISM_SIGN_IDENTITY | Точное имя Developer ID Application |
| PRISM_SIGN_P12 | Base64 экспортированного сертификата с приватным ключом |
| PRISM_SIGN_P12_PASSWORD | Пароль PKCS#12 |
| PRISM_NOTARY_P8 | Base64 ключа App Store Connect для нотарификации |
| PRISM_NOTARY_KEY_ID | Идентификатор ключа |
| PRISM_NOTARY_ISSUER | Идентификатор издателя ключа |

Создайте и отправьте тег формата `vX.Y.Z` после настройки секретов. Для существующего тега откройте **Actions → Release macOS → Run workflow** и укажите тег. Workflow публикует ZIP и его SHA-256. Если у тега уже есть черновик, файлы добавляются перед публикацией. Сертификат и ключ нотарификации хранятся во временной папке раннера на время сборки.

Для локальной установки используйте архив из GitHub или результат `make release` с тем же Developer ID Application. Сборка `make build` использует ad hoc подпись для разработки. Переход с неё на Developer ID может потребовать заново подтвердить доступы macOS.

В приложении **Prism → Проверить обновления…** открывает страницу нового стабильного выпуска для текущей архитектуры. Пользователь загружает архив и заменяет приложение.

[Developer ID и нотарификация у Apple](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)
