package vlesscore

import (
	"encoding/binary"
	"io"
	"net"
	"sync"
	"time"

	"github.com/eycorsican/go-tun2socks/core"
	"golang.org/x/net/proxy"
)

const maxDNSPacketSize = 4096

type dnsHandler struct {
	proxyAddr string
	next      core.UDPConnHandler
	slots     chan struct{}
	dialer    proxy.Dialer

	idleMu    sync.Mutex
	idleTimer map[core.UDPConn]*time.Timer
	closed    bool
}

func newDNSHandler(proxyAddr string, next core.UDPConnHandler) *dnsHandler {
	d, _ := proxy.SOCKS5("tcp", proxyAddr, nil, &net.Dialer{Timeout: 4 * time.Second})
	return &dnsHandler{
		proxyAddr: proxyAddr,
		next:      next,
		slots:     make(chan struct{}, 24),
		dialer:    d,
		idleTimer: make(map[core.UDPConn]*time.Timer),
	}
}

func (h *dnsHandler) scheduleClose(conn core.UDPConn, d time.Duration) {
	h.idleMu.Lock()
	defer h.idleMu.Unlock()
	if h.closed {
		_ = conn.Close()
		return
	}
	if t, ok := h.idleTimer[conn]; ok {
		t.Reset(d)
		return
	}
	h.idleTimer[conn] = time.AfterFunc(d, func() {
		h.idleMu.Lock()
		delete(h.idleTimer, conn)
		h.idleMu.Unlock()
		_ = conn.Close()
	})
}

func (h *dnsHandler) closeAll() {
	h.idleMu.Lock()
	h.closed = true
	conns := make([]core.UDPConn, 0, len(h.idleTimer))
	for c, t := range h.idleTimer {
		t.Stop()
		conns = append(conns, c)
	}
	h.idleTimer = make(map[core.UDPConn]*time.Timer)
	h.idleMu.Unlock()
	for _, c := range conns {
		_ = c.Close()
	}
}

func (h *dnsHandler) Connect(conn core.UDPConn, target *net.UDPAddr) error {
	if target != nil && target.Port == 53 {
		h.scheduleClose(conn, 6*time.Second)
		return nil
	}
	return h.next.Connect(conn, target)
}

func (h *dnsHandler) ReceiveTo(conn core.UDPConn, data []byte, addr *net.UDPAddr) error {
	if addr == nil || len(data) == 0 {
		return nil
	}
	if addr.Port != 53 {
		return h.next.ReceiveTo(conn, data, addr)
	}
	if len(data) > maxDNSPacketSize {
		return nil
	}
	h.scheduleClose(conn, 7*time.Second)

	msg := make([]byte, 2+len(data))
	binary.BigEndian.PutUint16(msg, uint16(len(data)))
	copy(msg[2:], data)
	dst := &net.UDPAddr{IP: append(net.IP(nil), addr.IP...), Port: 53}

	select {
	case h.slots <- struct{}{}:
		go func() {
			defer func() { <-h.slots }()
			h.resolve(conn, msg, dst)
		}()
	default:
		go func() {
			timer := time.NewTimer(1200 * time.Millisecond)
			defer timer.Stop()
			select {
			case h.slots <- struct{}{}:
				defer func() { <-h.slots }()
				h.resolve(conn, msg, dst)
			case <-timer.C:
			}
		}()
	}
	return nil
}

func (h *dnsHandler) resolve(conn core.UDPConn, msg []byte, dst *net.UDPAddr) {
	d := h.dialer
	if d == nil {
		var err error
		d, err = proxy.SOCKS5("tcp", h.proxyAddr, nil, &net.Dialer{Timeout: 4 * time.Second})
		if err != nil {
			return
		}
	}
	c, err := d.Dial("tcp", dst.String())
	if err != nil {
		return
	}
	defer c.Close()
	_ = c.SetDeadline(time.Now().Add(6 * time.Second))
	if _, err = c.Write(msg); err != nil {
		return
	}
	var n uint16
	if err = binary.Read(c, binary.BigEndian, &n); err != nil || n == 0 || int(n) > maxDNSPacketSize {
		return
	}
	reply := make([]byte, int(n))
	if _, err = io.ReadFull(c, reply); err == nil {
		_, _ = conn.WriteFrom(reply, dst)
		h.scheduleClose(conn, 500*time.Millisecond)
	}
}
