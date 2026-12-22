# Сборка Vertex

## GitHub Actions

Рекомендуемый путь — workflow `.github/workflows/build.yml` на macOS:

1. Push в `main` автоматически запускает сборку. Можно также открыть вкладку
   Actions, выбрать **Build jailbreak IPA** и нажать **Run workflow**.
2. Успешный workflow собирает Go core, Xcode app/extension, fake-sign через
   `ldid` и загружает артефакт **`vertex-2.4.1-ipa`**.
3. В артефакте находится **`vertex_v2.4.1.ipa`**. Проверяй версию и build внутри
   IPA, чтобы не раздавать файл из более старого запуска.

Fake-sign предназначен для jailbreak-устройства с AppSync Unified. Это не
подпись Apple Developer и не сборка для App Store.

## Локальная сборка ядра

Нужен Mac с Xcode, Go 1.20.x (строго, новее не подходит для iOS 12), XcodeGen и `ldid`:

```bash
brew install xcodegen ldid
./scripts/build-core.sh
```

Скрипт собирает `XrayFramework/VlessCore.xcframework` через gomobile. Затем
проект можно сгенерировать так:

```bash
sed -i '' 's/REPLACE_WITH_YOUR_TEAM_ID//g' project.yml
xcodegen
```

Для полной IPA-сборки и fake-sign используй workflow как источник точных
`xcodebuild`, entitlement и упаковочных команд. В workflow нет требования
платного Developer аккаунта: он использует jailbreak fake-sign `ldid`.

## Установка и проверка

- Минимальная версия — iOS 12.0, целевая архитектура — arm64.
- При первом подключении разреши создание VPN-профиля в системном окне.
- После запуска Vertex добавь профиль или подписку, выбери сервер и нажми
  «Подключить».
- Если VPN отключается, смотри текст и этап запуска на главном экране. Для
  системных логов подключи устройство к Console.app и отфильтруй
  `VlessPacketTunnel`.

Сборка CI проверяет компиляцию и упаковку. Работу соединения нужно отдельно
проверять на устройстве с реальным сервером и подпиской.
