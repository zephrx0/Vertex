// Package vlesscore объединяет минимальное ядро Xray (только VLESS + SOCKS5)
// и go-tun2socks (lwIP) в один фреймворк VlessCore.xcframework (gomobile bind).
package vlesscore

import (
	"errors"
	"io"
	"net"
	"runtime"
	"runtime/debug"
	"strconv"
	"sync"
	"time"

	"github.com/eycorsican/go-tun2socks/core"
	"github.com/eycorsican/go-tun2socks/proxy/socks"

	xraycore "github.com/xtls/xray-core/core"
)

func init() {
	if runtime.GOMAXPROCS(0) > 2 {
		runtime.GOMAXPROCS(2)
	}
	debug.SetGCPercent(100)
	debug.SetMemoryLimit(12 << 20)
}

type PacketSink interface {
	WritePacket(pkt []byte) error
}

var (
	xrayMu   sync.Mutex
	instance *xraycore.Instance

	tunMu sync.RWMutex
	stack core.LWIPStack
)

func XrayStart(jsonConfig string) error {
	xrayMu.Lock()
	defer xrayMu.Unlock()

	if instance != nil {
		_ = instance.Close()
		instance = nil
	}

	cfg, err := buildXrayConfig(jsonConfig)
	if err != nil {
		return err
	}
	inst, err := xraycore.New(cfg)
	cfg = nil
	if err != nil {
		return err
	}
	if err := inst.Start(); err != nil {
		_ = inst.Close()
		return err
	}
	instance = inst
	runtime.GC()
	return nil
}

func XrayStop() error {
	xrayMu.Lock()
	inst := instance
	instance = nil
	xrayMu.Unlock()

	var err error
	if inst != nil {
		err = inst.Close()
	}
	debug.FreeOSMemory()
	return err
}

type sinkWriter struct {
	sink PacketSink
}

func (w *sinkWriter) Write(p []byte) (int, error) {
	if len(p) == 0 {
		return 0, nil
	}
	buf := make([]byte, len(p))
	copy(buf, p)
	if err := w.sink.WritePacket(buf); err != nil {
		return 0, err
	}
	return len(p), nil
}

func (w *sinkWriter) Close() error { return nil }

func TunStart(sink PacketSink, socksAddr string, mtu int, udpTimeoutSec int) error {
	if sink == nil {
		return errors.New("nil PacketSink")
	}
	host, portStr, err := net.SplitHostPort(socksAddr)
	if err != nil {
		return err
	}
	portNum, err := strconv.ParseUint(portStr, 10, 16)
	if err != nil {
		return err
	}
	if mtu <= 0 {
		mtu = 1500
	}
	if udpTimeoutSec <= 0 {
		udpTimeoutSec = 30
	}

	tunMu.Lock()
	defer tunMu.Unlock()

	if stack != nil {
		_ = stack.Close()
		stack = nil
	}

	core.RegisterOutputFn((&sinkWriter{sink: sink}).Write)
	core.RegisterTCPConnHandler(socks.NewTCPHandler(host, uint16(portNum)))
	core.RegisterUDPConnHandler(socks.NewUDPHandler(host, uint16(portNum),
		time.Duration(udpTimeoutSec)*time.Second))

	st := core.NewLWIPStack()
	if st == nil {
		return errors.New("NewLWIPStack returned nil")
	}
	stack = st
	return nil
}

func TunInput(packet []byte) {
	if len(packet) == 0 {
		return
	}
	tunMu.RLock()
	st := stack
	if st == nil {
		tunMu.RUnlock()
		return
	}
	_, _ = st.Write(packet)
	tunMu.RUnlock()
}

func TunStop() error {
	tunMu.Lock()
	st := stack
	stack = nil
	core.RegisterOutputFn(func(data []byte) (int, error) {
		return len(data), io.EOF
	})
	tunMu.Unlock()

	var err error
	if st != nil {
		err = st.Close()
	}
	return err
}

func TrimMemory() {
	debug.FreeOSMemory()
}

func MeasureDial(host string, port int, timeoutMs int) int64 {
	if host == "" || port <= 0 || port > 65535 {
		return -1
	}
	if timeoutMs <= 0 {
		timeoutMs = 4000
	}
	target := net.JoinHostPort(host, strconv.Itoa(port))
	start := time.Now()
	conn, err := net.DialTimeout("tcp", target, time.Duration(timeoutMs)*time.Millisecond)
	if err != nil {
		return -1
	}
	ms := time.Since(start).Milliseconds()
	_ = conn.Close()
	if ms < 1 {
		ms = 1
	}
	return ms
}

func Version() string {
	return "xray-core " + xraycore.Version() + " (vless-lite) + go-tun2socks"
}
