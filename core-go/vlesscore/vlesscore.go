// Package vlesscore — обёртка для gomobile bind.
//
// Экспортирует в приложение (после сборки имена получают префикс Vlesscore):
//
//	XrayStart(configJSON) / XrayStop()              — ядро Xray (VLESS-outbound, SOCKS5-вход)
//	TunStart(sink, proxyAddr, mtu, udpTimeoutSec)   — userspace TCP/IP-стек (lwIP) -> SOCKS5
//	TunInput(pkt)                                   — IP-пакет из TUN внутрь стека
//	TunStop()                                       — остановка стека
//	MeasureDial(host, port, timeoutMs)              — прямой TCP-пинг из процесса расширения
//	YamlToJson(yamlText)                            — разбор Clash/Mihomo YAML (yaml.v3 -> JSON)
//	PacketSink                                      — интерфейс приёмника пакетов (реализуется в Swift)
package vlesscore

import (
	"errors"
	"net"
	"runtime"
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

// На iOS 12 лимит памяти (Jetsam) для PacketTunnelExtension на 1 ГБ устройствах
// (iPhone 5s / 6) составляет ~15 МБ. Рабочий набор Xray + uTLS + lwIP занимает ~7–8 МБ:
// при старом потолке 8 МБ и урезанном GCPercent рантайм Go 1.20 уходил в непрерывный
// GC-трэшинг на двухъядерном A7. Лимит 12 МБ со стандартным GOGC=100 убирает лишние
// сборки мусора в простое и включает мягкое сжатие кучи только вблизи реального потолка.
func init() {
	if runtime.GOMAXPROCS(0) > 2 {
		runtime.GOMAXPROCS(2)
	}
	debug.SetMemoryLimit(12 << 20)
	debug.SetGCPercent(100)
}

func TrimMemory() {
	debug.FreeOSMemory()
}

var (
	lifecycleMu sync.Mutex
	tunMu       sync.RWMutex
	instance    *xcore.Instance
	stack       core.LWIPStack
	activeDNS   *dnsHandler
	activeSink  atomic.Value // sinkHolder{PacketSink}
)

type sinkHolder struct {
	s PacketSink
}

type PacketSink interface {
	WritePacket(pkt []byte) error
}

func MeasureDial(host string, port int, timeoutMs int) int64 {
	cleanHost := strings.Trim(strings.TrimSpace(host), "[]")
	if cleanHost == "" || port <= 0 || port > 65535 {
		return -1
	}
	if timeoutMs <= 0 {
		timeoutMs = 4000
	}
	target := net.JoinHostPort(cleanHost, strconv.Itoa(port))
	start := time.Now()
	conn, err := net.DialTimeout("tcp", target, time.Duration(timeoutMs)*time.Millisecond)
	if err != nil {
		return -1
	}
	_ = conn.Close()
	ms := time.Since(start).Milliseconds()
	if ms < 1 {
		ms = 1
	}
	return ms
}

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
	cfg = nil
	if err != nil {
		return err
	}
	ins, err := xcore.New(pb)
	pb = nil
	if err != nil {
		return err
	}
	if err = ins.Start(); err != nil {
		return err
	}
	instance = ins
	runtime.GC()
	return nil
}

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

func TunStart(sinkArg PacketSink, proxyAddr string, mtu int, udpTimeoutSec int) error {
	lifecycleMu.Lock()
	defer lifecycleMu.Unlock()

	tunMu.Lock()
	if stack != nil {
		tunMu.Unlock()
		return errors.New("tun already running")
	}
	tunMu.Unlock()

	if sinkArg == nil {
		return errors.New("packet sink is nil")
	}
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

	dh := newDNSHandler(proxyAddr, socks.NewUDPHandler(host, port, timeout))
	activeSink.Store(sinkHolder{s: sinkArg})

	core.RegisterTCPConnHandler(socks.NewTCPHandler(host, port))
	core.RegisterUDPConnHandler(dh)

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
		pkt := make([]byte, len(data))
		copy(pkt, data)
		if err := h.s.WritePacket(pkt); err != nil {
			return 0, err
		}
		return len(data), nil
	})

	tunMu.Lock()
	stack = core.NewLWIPStack()
	activeDNS = dh
	tunMu.Unlock()
	_ = mtu
	return nil
}

func TunInput(pkt []byte) {
	if len(pkt) == 0 {
		return
	}
	tunMu.RLock()
	st := stack
	if st != nil {
		_, _ = st.Write(pkt)
	}
	tunMu.RUnlock()
}

func TunStop() error {
	lifecycleMu.Lock()
	defer lifecycleMu.Unlock()

	activeSink.Store(sinkHolder{s: nil})

	tunMu.Lock()
	st := stack
	dh := activeDNS
	stack = nil
	activeDNS = nil
	core.RegisterOutputFn(func([]byte) (int, error) { return 0, nil })
	tunMu.Unlock()

	if dh != nil {
		dh.closeAll()
	}
	if st == nil {
		return nil
	}
	return st.Close()
}
