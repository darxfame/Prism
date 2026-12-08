# Публикация Markfern

GitHub Actions собирает тестовый архив для Apple Silicon при изменениях в main и pull request. Подписанный выпуск создаётся по тегу vX.Y.Z после проверки сборки, подписи Developer ID, нотарификации и проверки Gatekeeper. Пока реквизиты подписи не настроены, доступны тестовые артефакты Actions.

## Идентичность приложения

Имя приложения Markfern. Идентификатор local.readwrite.markdown сохранён от Read & Write, чтобы обновления использовали те же настройки и системные привязки. Для публичных выпусков используйте Developer ID Application одной Apple-команды. Сохраните исходный идентификатор при выпуске новых версий. При смене сертификата проверьте требование подписи в старой и новой сборках командой codesign -dr -.

## Локальный подписанный выпуск

Установите Xcode и Temurin JDK 21 для архитектуры сборки. Импортируйте Developer ID Application в Keychain и настройте профиль через xcrun notarytool store-credentials. Затем выполните.

    export MARKFERN_SIGN_IDENTITY='Developer ID Application: имя разработчика (идентификатор команды)'
    export MARKFERN_NOTARY_PROFILE='markfern'
    make release VERSION=0.1.0

Скрипт подпишет приложение и встроенный Java, проверит рендеринг PlantUML, дождётся нотарификации и сохранит ZIP в .build/release-arm64/. Имя файла для Release — Markfern-macOS-arm64.zip.

## Выпуск из GitHub Actions

Добавьте репозиторию следующие секреты в **Settings → Secrets and variables → Actions**.

| Секрет | Содержимое |
| --- | --- |
| MARKFERN_SIGN_IDENTITY | Точное имя Developer ID Application |
| MARKFERN_SIGN_P12 | Base64 экспортированного сертификата с приватным ключом |
| MARKFERN_SIGN_P12_PASSWORD | Пароль PKCS#12 |
| MARKFERN_NOTARY_P8 | Base64 ключа App Store Connect для нотарификации |
| MARKFERN_NOTARY_KEY_ID | Идентификатор ключа |
| MARKFERN_NOTARY_ISSUER | Идентификатор издателя ключа |

Создайте и отправьте тег v0.1.0 после настройки секретов. Release workflow проверяет тег, подписывает и нотарифицирует приложение, затем публикует ZIP. Приватные ключи загружаются только во временный Keychain раннера.

В приложении **Markfern → Проверить обновления…** открывает страницу нового стабильного выпуска для текущей архитектуры. Пользователь загружает архив и заменяет приложение.

[Developer ID и нотарификация у Apple](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)
