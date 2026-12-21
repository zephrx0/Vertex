// Package vlesscore — обёртка для gomobile bind.
//
// Экспортирует в приложение (после сборки имена получают префикс Vlesscore):
//
//	XrayStart(configJSON) / XrayStop()              — ядро Xray (VLESS-outbound, SOCKS5-вход)
//	TunStart(sink, proxyAddr, mtu, udpTimeoutSec)   — userspace TCP/IP-стек (lwIP) -> SOCKS5
//	TunInput(pkt)                                   — IP-пакет из TUN внутрь стека
//	TunStop()                                       — остановка стека
//	MeasureTCPConnect(host, port, timeoutMs)        — замер реального TCP-рукопожатия до сервера
//	PacketSink                                      — интерфейс приёмника пакетов (реализуется в Swift)
//
// Стек go-tun2socks работает БЕЗ файлового дескриптора TUN: пакеты приходят
// через TunInput (из NEPacketTunnelFlow.readPackets), уходят через PacketSink
// (в NEPacketTunnelFlow.writePackets). Приватные KVC-трюки не используются.
package vlesscore

import (
	"errors"
	"net"
	"runtime/debug"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/eycorsican/go-tun2socks/core"
	"github.com/eycorsican/go-tun2socks/proxy/socks"

	xcore "github.com/xtls/xray-core/core"
	"github.com/xtls/xray-core/infra/conf/serial"
	// Keep only the handlers and transports this VLESS client can use. The full
	// Xray distro also pulls in unrelated proxies and command services, which
	// wastes the tiny Network Extension memory budget on iOS 12 / iPhone 5s.
	_ "github.com/xtls/xray-core/app/dispatcher"
	_ "github.com/xtls/xray-core/app/log"
	_ "github.com/xtls/xray-core/app/policy"
	_ "github.com/xtls/xray-core/app/proxyman/inbound"
	_ "github.com/xtls/xray-core/app/proxyman/outbound"
	_ "github.com/xtls/xray-core/app/router"
	_ "github.com/xtls/xray-core/proxy/socks"
	_ "github.com/xtls/xray-core/proxy/vless/outbound"
	_ "github.com/xtls/xray-core/transport/internet/grpc"
	_ "github.com/xtls/xray-core/transport/internet/headers/http"
	_ "github.com/xtls/xray-core/transport/internet/headers/noop"
	_ "github.com/xtls/xray-core/transport/internet/headers/tls"
	_ "github.com/xtls/xray-core/transport/internet/http"
	_ "github.com/xtls/xray-core/transport/internet/reality"
	_ "github.com/xtls/xray-core/transport/internet/tagged/taggedimpl"
	_ "github.com/xtls/xray-core/transport/internet/tcp"
	_ "github.com/xtls/xray-core/transport/internet/tls"
	_ "github.com/xtls/xray-core/transport/internet/udp"
	_ "github.com/xtls/xray-core/transport/internet/websocket"
)

// iOS 12 packet-tunnel extensions on 1 GB RAM devices (iPhone 5s / 6) have a
// tight ~15 MB jetsam budget. Keep Go heap aggressive and bounded.
func init() {
	debug.SetMemoryLimit(8 << 20)
	debug.SetGCPercent(40)
}

// TrimMemory releases idle Go heap pages when iOS reports memory pressure.
func TrimMemory() {
	debug.FreeOSMemory()
}

var (
	lifecycleMu sync.Mutex
	tunMu       sync.RWMutex
	instance    *xcore.Instance
	stack       core.LWIPStack
	activeSink  atomic.Value // хранит sinkHolder{PacketSink}
)

type sinkHolder struct {
	s PacketSink
}

// PacketSink получает исходящие IP-пакеты из TCP/IP-стека.
type PacketSink interface {
	WritePacket(pkt []byte) error
}

// MeasureTCPConnect замеряет реальное время TCP-рукопожатия (в мс) из процесса
// PacketTunnelExtension. Сокеты расширения НЕ заворачиваются обратно в utun,
// поэтому замер идёт напрямую до удалённого VLESS-сервера, а не в локальный lwIP.
func MeasureTCPConnect(host string, port int, timeoutMs int) (int64, error) {
	if host == "" || port <= 0 || port > 65535 {
		return -1, errors.New("invalid target")
	}
	if timeoutMs <= 0 {
		timeoutMs = 4000
	}
	target := net.JoinHostPort(host, strconv.Itoa(port))
	start := time.Now()
	conn, err := net.DialTimeout("tcp", target, time.Duration(timeoutMs)*time.Millisecond)
	if err != nil {
		return -1, err
	}
	_ = conn.Close()
	ms := time.Since(start).Milliseconds()
	if ms < 1 {
		ms = 1
	}
	return ms, nil
}

// XrayStart запускает ядро Xray с JSON-конфигом.
func XrayStart(configJSON string) error {
	lifecycleMu.Lock()
	defer lifecycleMu.Unlock()
	if instance != nil {
		return errors.New("xray already running")
	}
	cfg, err := serial.DecodeJSONConfig(strings.NewReader(configJSON))
	if err != nil {
		return err
	}
	pb, err := cfg.Build()
	if err != nil {
		return err
	}
	ins, err := xcore.New(pb)
	if err != nil {
		return err
	}
	if err = ins.Start(); err != nil {
		return err
	}
	instance = ins
	return nil
}

// XrayStop останавливает ядро Xray.
func XrayStop() error {
	lifecycleMu.Lock()
	defer lifecycleMu.Unlock()
	if instance == nil {
		return nil
	}
	err := instance.Close()
	instance = nil
	return err
}

// TunStart поднимает userspace TCP/IP-стек (lwIP) и направляет все
// соединения в SOCKS5-прокси proxyAddr (обычно "127.0.0.1:10808").
func TunStart(sinkArg PacketSink, proxyAddr string, mtu int, udpTimeoutSec int) error {
	lifecycleMu.Lock()
	defer lifecycleMu.Unlock()

	tunMu.Lock()
	if stack != nil {
		tunMu.Unlock()
		return errors.New("tun already running")
	}
	tunMu.Unlock()

	ta, err := net.ResolveTCPAddr("tcp", proxyAddr)
	if err != nil {
		return err
	}
	host := ta.IP.String()
	port := uint16(ta.Port)
	if udpTimeoutSec <= 0 {
		udpTimeoutSec = 30
	}
	timeout := time.Duration(udpTimeoutSec) * time.Second

	activeSink.Store(sinkHolder{s: sinkArg})

	core.RegisterTCPConnHandler(socks.NewTCPHandler(host, port))
	core.RegisterUDPConnHandler(newDNSHandler(proxyAddr, socks.NewUDPHandler(host, port, timeout)))

	// OutputFn может вызываться как из TunInput, так и из фонового таймера lwIP.
	// Чтение sink через atomic.Value исключает дедлок с TunStop.
	core.RegisterOutputFn(func(data []byte) (int, error) {
		if len(data) == 0 {
			return 0, nil
		}
		v := activeSink.Load()
		if v == nil {
			return len(data), nil
		}
		h, ok := v.(sinkHolder)
		if !ok || h.s == nil {
			return len(data), nil
		}
		// Копируем буфер lwIP до передачи через мост gomobile, чтобы фоновые
		// очереди на стороне Swift могли безопасно отправлять пакеты пачками.
		pkt := make([]byte, len(data))
		copy(pkt, data)
		if err := h.s.WritePacket(pkt); err != nil {
			return 0, err
		}
		return len(data), nil
	})

	tunMu.Lock()
	stack = core.NewLWIPStack()
	tunMu.Unlock()
	_ = mtu // lwIP внутри go-tun2socks собран с MTU 1500; интерфейс utun также ставим в 1500
	return nil
}

// TunInput подаёт один IP-пакет из TUN в стек.
// Сериализован через tunMu, но не блокирует фоновый OutputFn при остановке.
func TunInput(pkt []byte) {
	if len(pkt) == 0 {
		return
	}
	tunMu.Lock()
	st := stack
	if st != nil {
		_, _ = st.Write(pkt)
	}
	tunMu.Unlock()
}

// TunStop останавливает стек и закрывает все соединения без риска дедлока с OutputFn.
func TunStop() error {
	lifecycleMu.Lock()
	defer lifecycleMu.Unlock()

	// Сначала отключаем sink, чтобы фоновый таймер lwIP не завис в Swift-очереди.
	activeSink.Store(sinkHolder{s: nil})

	tunMu.Lock()
	st := stack
	stack = nil
	tunMu.Unlock()

	if st == nil {
		return nil
	}
	return st.Close()
}
