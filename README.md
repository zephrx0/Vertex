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
вручную через Actions → Build jailbreak IPA → Run workflow. Он fake-sign app,
Packet Tunnel и встроенные библиотеки через `ldid`, включая entitlement
`application-identifier`. Файл `vless-ios12-fakesigned.ipa` появится в Artifacts.

Это jailbreak-подпись, не сертификат Apple. Для установки нужны jailbreak и
AppSync Unified. IPA включает entitlement `packet-tunnel-provider` для VPN.

Для ручной сборки см. [BUILD.md](BUILD.md).
