# Vertex

[![Version](https://img.shields.io/badge/version-2.0-blue)](https://github.com/zephrx0/Vertex)
[![iOS](https://img.shields.io/badge/iOS-12%2B-lightgrey)](https://github.com/zephrx0/Vertex)
[![Platform](https://img.shields.io/badge/platform-iPhone%20arm64-black)](https://github.com/zephrx0/Vertex)

Компактный VLESS-клиент для iPhone на iOS 12 и новее. Интерфейс на UIKit,
VPN работает через системное расширение Packet Tunnel. Поддерживается iPhone 5s
с iOS 12.5.x.

<p align="center">
  <img src="docs/images/vertex-main-screen.jpg" width="320" alt="Главный экран Vertex 2.0">
</p>

## Возможности

- Импорт VLESS-профилей по ссылке или QR-коду.
- Подписки в виде ссылок, base64, Clash/Mihomo YAML и Xray/Sing-box JSON.
- Поддержка TCP, TLS, Reality, WebSocket, gRPC и HTTP-транспорта.
- Подключение VPN, выбор сервера, счётчики трафика и проверка TCP-пинга.
- IPv4 и IPv6 маршруты через пакетный туннель.
- Необязательная отправка постоянного UUID HWID в заголовках запроса подписки.
- Отображение этапа запуска и последней причины остановки VPN.

## Установка

Сборка предназначена для устройства с jailbreak и AppSync Unified. Это IPA с
fake-sign, не сборка для App Store и не подпись Apple Developer.

Скачайте [vertex_v2.0.ipa из последнего релиза](https://github.com/zephrx0/Vertex/releases/latest/download/vertex_v2.0.ipa)
и установите его на совместимое устройство.

В приложении добавьте VLESS-профиль или подписку, выберите сервер и нажмите
«Подключить». При первом запуске подтвердите добавление VPN-конфигурации.

## Как работает подключение

```text
NEPacketTunnelFlow → go-tun2socks / lwIP → SOCKS5 127.0.0.1:10808
                   → Xray-core → VLESS-сервер
```

Vertex использует Xray-core 1.8.3 и go-tun2socks 1.16.11. Приложение и
расширение обмениваются выбранным профилем через App Group. Пинг показывает
время установки TCP-соединения с сервером; он не проверяет VLESS handshake.
DNS-запросы через UDP/53 проксируются внутри SOCKS5 по TCP через VLESS.

## Сборка

Основной путь — GitHub Actions на macOS. Workflow использует Go 1.20.14,
собирает ядро и приложение, затем упаковывает fake-signed IPA.

Для локальной сборки ядра нужны Mac, Xcode, Go 1.20.x, XcodeGen и `ldid`:

```bash
brew install xcodegen ldid
./scripts/build-core.sh
```

Сборка в CI подтверждает компиляцию и упаковку. Работу VPN нужно отдельно
проверять на iPhone с реальным профилем и сервером.
