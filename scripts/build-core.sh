#!/bin/bash
# Сборка VlessCore.xcframework (Xray-core + go-tun2socks/lwIP) для iOS 12+.
# Запускать на Маке из корня репозитория:  ./scripts/build-core.sh
set -euo pipefail

IOS_MIN=12.0
# iOS 12 поддерживается только до Go 1.20 (https://go.dev/wiki/Darwin).
# Ядро, собранное более новым Go, падает на iPhone 5s при запуске.
MOBILE_VERSION=v0.0.0-20240806205939-81131f6468ab   # последний gomobile под Go < 1.21
case "$(go env GOVERSION)" in
  go1.20*) ;;
  *) echo "Нужен Go 1.20.x, найден $(go env GOVERSION)" >&2; exit 1 ;;
esac
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT_DIR="$ROOT_DIR/XrayFramework"

echo "== 1/3 Подготавливаем модуль ядра =="
cd "$ROOT_DIR/core-go"
if [ ! -f go.sum ]; then
  GO111MODULE=on go mod tidy   # подтянет xray-core 1.8.3 и go-tun2socks 1.16.11 (+ indirect)
fi
GO111MODULE=on go test ./vlesscore || { GO111MODULE=on go mod tidy && GO111MODULE=on go test ./vlesscore; }

echo "== 2/3 Устанавливаем gomobile =="
export GOBIN="$(go env GOPATH)/bin"
export PATH="$GOBIN:$PATH"
GO111MODULE=on go get golang.org/x/mobile@$MOBILE_VERSION
# -linkmode=external добавляет LC_UUID, без него новые macOS не запускают бинарники Go 1.20
GO111MODULE=on go install -ldflags=-linkmode=external golang.org/x/mobile/cmd/gomobile@$MOBILE_VERSION
GO111MODULE=on go install -ldflags=-linkmode=external golang.org/x/mobile/cmd/gobind@$MOBILE_VERSION
test -x "$GOBIN/gomobile"
test -x "$GOBIN/gobind"
command -v gomobile
command -v gobind
# gomobile init installs gobind@latest, which can require a newer Go version.
# The pinned gobind is already installed above; iOS builds do not need init.

echo "== 3/3 gomobile bind =="
mkdir -p "$OUT_DIR"
GO111MODULE=on gomobile bind \
  -target=ios -iosversion "$IOS_MIN" \
  -ldflags="-s -w" \
  -o "$OUT_DIR/VlessCore.xcframework" \
  ./vlesscore

echo "Готово: $OUT_DIR/VlessCore.xcframework"
echo "Далее: замените REPLACE_WITH_YOUR_TEAM_ID в project.yml и выполните: xcodegen"
