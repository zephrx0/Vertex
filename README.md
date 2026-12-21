# VLESS Lite for iOS 12

Минимальный UIKit-клиент для iOS 12.0+ с Xray-core и Packet Tunnel. Импортирует
`vless://` и URL подписок, в том числе из QR-кода.

## HWID

При первом запуске создаётся постоянный UUID устройства. Экран «HWID» показывает
его и позволяет включать или выключать передачу. Когда передача включена,
приложение добавляет `X-HWID: <UUID>` только к HTTP-запросу подписки. Сам UUID
хранится в App Group и не меняется при перезапуске приложения.

## Сборка через GitHub Actions

Workflow `.github/workflows/build.yml` запускает сборку после push в `main` или
вручную через Actions → Build IPA (unsigned) → Run workflow. Готовый файл
`vless-ios12-unsigned.ipa` появится в Artifacts завершённого запуска.

Сборка не подписана сертификатом Apple. Для установки используй jailbreak-
совместимый способ установки IPA. Packet Tunnel также требует, чтобы iOS
разрешила entitlement `packet-tunnel-provider`; это зависит от способа подписи
и конфигурации jailbreak.

Для ручной сборки см. [BUILD.md](BUILD.md).
