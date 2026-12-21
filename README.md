# Vertex

Vertex — компактный VLESS-клиент для iOS 12 и новее. Интерфейс написан на UIKit,
а системное VPN-подключение работает через `NEPacketTunnelProvider`. Проект
собирается для arm64 и рассчитан в том числе на iPhone 5s с iOS 12.5.x.

Текущая версия в исходниках — **1.8 (build 9)**. Это jailbreak IPA с fake-sign,
не App Store-сборка. Для установки на устройство нужны jailbreak и AppSync
Unified.

## Возможности

- VLESS-профили из `vless://` ссылок и QR-кодов.
- Подписки в виде списка ссылок, base64, Clash/Mihomo YAML и Xray/Sing-box JSON.
- Постоянный UUID HWID и переключатель отправки заголовка `X-HWID` при загрузке
  подписки.
- Подключение и отключение VPN, список серверов, TCP-проверка пинга и счётчики
  трафика.
- IPv4/IPv6 маршруты через пакетный туннель.
- Диагностика этапа запуска VPN, чтобы показать место обрыва, когда расширение
  завершилось без системного текста ошибки.

## Как проходит трафик

```text
UIKit app
  └─ ServerStore в App Group
      └─ Packet Tunnel extension
          ├─ NEPacketTunnelFlow.readPackets
          ├─ go-tun2socks / lwIP
          └─ локальный SOCKS5 127.0.0.1:10808
              └─ Xray-core → VLESS server
```

Профиль и выбранный индекс сохраняются через App Group `group.vless.shared`.
Расширение поднимает Xray-core с локальным SOCKS5-входом, а lwIP передаёт туда
пакеты из `NEPacketTunnelFlow`. Обратные пакеты записываются в `packetFlow`.
Файловый TUN-дескриптор и приватные KVC API не используются.

Встроенное ядро — Xray-core **1.8.24** и go-tun2socks **1.16.11**. В Xray
регистрируются VLESS outbound, локальный SOCKS inbound и используемые
транспорты: TCP, TLS, Reality, WebSocket, gRPC, HTTP/HTTPUpgrade и XHTTP.
Параметры выбранного профиля собираются в `PacketTunnelProvider.xrayConfig(for:)`.

## HWID и подписки

HWID в Vertex — постоянный UUID, который генерируется при первом обращении и
хранится в App Group. Это не серийный номер и не аппаратный идентификатор iPhone.
При включённом переключателе подписка получает `X-HWID`, `X-Device-OS`,
`X-Ver-OS` и `X-Device-Model`. При выключенном — эти заголовки устройства не
добавляются. Сам UUID входит только в запрос подписки; VLESS-серверу он отдельно
не передаётся.

Запрос подписки использует User-Agent `Happ/6.6.0/ios`, потому что некоторые
панели выбирают формат ответа по User-Agent. QR-сканер принимает как отдельную
`vless://` ссылку, так и URL подписки.

Пинг — это время установки TCP-соединения с адресом и портом выбранного узла.
Он не проверяет UUID, Reality handshake или скорость передачи через VPN.

## Структура проекта

| Путь | Назначение |
| --- | --- |
| `VlessApp/` | UIKit-экран, подписки, QR, модели профиля, настройки HWID и VPN manager |
| `VlessPacketTunnel/` | Network Extension, маршруты, packet-flow pump и диагностика запуска |
| `core-go/vlesscore/` | Go-обёртка Xray-core и go-tun2socks для gomobile |
| `scripts/build-core.sh` | Сборка `VlessCore.xcframework` |
| `project.yml` | XcodeGen targets, bundle IDs, deployment target и зависимости |
| `.github/workflows/build.yml` | Сборка и fake-sign IPA на macOS runner |
| `AGENTS.md` | Архитектурные правила для кодовых агентов |

## Сборка IPA

Основной и проверенный путь — GitHub Actions:

1. Отправить изменения в `main` либо запустить workflow **Build jailbreak IPA**
   вручную.
2. Дождаться успешных шагов сборки Go core, Xcode и fake-sign.
3. Скачать artifact **`vertex-1.8-ipa`**. Внутри находится
   **`vertex_v1.8.ipa`**.

Workflow использует Go 1.26.x, Xcode, XcodeGen и `ldid`. Fake-sign проставляет
`application-identifier` и entitlement packet-tunnel-provider; он не создаёт
подпись Apple Developer. Для локальной сборки ядра см. `scripts/build-core.sh`.

При выпуске новой версии обновляй version/build в обоих `Info.plist`, имя IPA и
имя artifact в workflow. У каждого artifact должно быть своё имя, чтобы его
можно было отличить от старых сборок.

## Диагностика

Общий заголовок главного экрана показывает системное состояние VPN. Расширение
сохраняет этап запуска в `tun.last.phase` и текст ошибки в `tun.last.issue`
внутри App Group. Основные этапы: `provider-started`, `network-settings`,
`xray-start`, `tun-stack-start` и `running`. Если процесс расширения был убит
системой до `stopTunnel`, последний записанный этап остаётся доступен приложению.

Системные сообщения расширения можно смотреть в Console.app по процессу
`VlessPacketTunnel`. Не добавляй в логи полную ссылку подписки, UUID профиля,
HWID или другие секреты.

Сборка в GitHub Actions подтверждает компиляцию, fake-sign и состав IPA. Работу
самого туннеля необходимо проверять на iPhone с конкретной подпиской и сервером.
