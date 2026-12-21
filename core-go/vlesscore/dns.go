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

// DNS (UDP/53) уходит по TCP через локальный SOCKS5: не зависит от поддержки UDP на VLESS-сервере.
type dnsHandler struct {
	proxyAddr string
	next      core.UDPConnHandler
	slots     chan struct{}
	idleMu    sync.Mutex
	idleTimer map[core.UDPConn]*time.Timer
}

func newDNSHandler(proxyAddr string, next core.UDPConnHandler) *dnsHandler {
	return &dnsHandler{
		proxyAddr: proxyAddr,
		next:      next,
		// 48 слотов хватает на залп Safari при открытии тяжёлых страниц, но не раздувает память на iPhone 5s.
		slots:     make(chan struct{}, 48),
		idleTimer: make(map[core.UDPConn]*time.Timer),
	}
}

func (h *dnsHandler) touchConn(conn core.UDPConn) {
	h.idleMu.Lock()
	defer h.idleMu.Unlock()
	if t, ok := h.idleTimer[conn]; ok {
		t.Reset(20 * time.Second)
		return
	}
	h.idleTimer[conn] = time.AfterFunc(20*time.Second, func() {
		h.idleMu.Lock()
		delete(h.idleTimer, conn)
		h.idleMu.Unlock()
		_ = conn.Close()
	})
}

func (h *dnsHandler) Connect(conn core.UDPConn, target *net.UDPAddr) error {
	if target != nil && target.Port == 53 {
		h.touchConn(conn)
		return nil
	}
	return h.next.Connect(conn, target)
}

func (h *dnsHandler) ReceiveTo(conn core.UDPConn, data []byte, addr *net.UDPAddr) error {
	if addr == nil {
		return nil
	}
	if addr.Port != 53 {
		return h.next.ReceiveTo(conn, data, addr)
	}
	if len(data) == 0 || len(data) > 4096 {
		return nil
	}
	h.touchConn(conn)

	msg := make([]byte, 2+len(data))
	binary.BigEndian.PutUint16(msg, uint16(len(data)))
	copy(msg[2:], data)
	dst := &net.UDPAddr{IP: append(net.IP(nil), addr.IP...), Port: 53}

	go func() {
		// Короткое ожидание слота вместо мгновенного дропа при залпе DNS-запросов.
		timer := time.NewTimer(1500 * time.Millisecond)
		select {
		case h.slots <- struct{}{}:
			timer.Stop()
			defer func() { <-h.slots }()
			h.resolve(conn, msg, dst)
		case <-timer.C:
			return
		}
	}()
	return nil
}

func (h *dnsHandler) resolve(conn core.UDPConn, msg []byte, dst *net.UDPAddr) {
	d, err := proxy.SOCKS5("tcp", h.proxyAddr, nil, &net.Dialer{Timeout: 4 * time.Second})
	if err != nil {
		return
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
	if err = binary.Read(c, binary.BigEndian, &n); err != nil || n == 0 {
		return
	}
	reply := make([]byte, n)
	if _, err = io.ReadFull(c, reply); err == nil {
		_, _ = conn.WriteFrom(reply, dst)
		h.touchConn(conn)
	}
}
