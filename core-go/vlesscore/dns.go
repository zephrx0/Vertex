package vlesscore

import (
	"encoding/binary"
	"io"
	"net"
	"time"

	"github.com/eycorsican/go-tun2socks/core"
	"golang.org/x/net/proxy"
)

// DNS (UDP/53) уходит по TCP через SOCKS5: не зависит от поддержки UDP на сервере.
type dnsHandler struct {
	proxyAddr string
	next      core.UDPConnHandler
	slots     chan struct{}
}

func (h *dnsHandler) Connect(conn core.UDPConn, target *net.UDPAddr) error {
	if target != nil && target.Port == 53 {
		time.AfterFunc(15*time.Second, func() { conn.Close() })
		return nil
	}
	return h.next.Connect(conn, target)
}

func (h *dnsHandler) ReceiveTo(conn core.UDPConn, data []byte, addr *net.UDPAddr) error {
	if addr.Port != 53 {
		return h.next.ReceiveTo(conn, data, addr)
	}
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
	default: // перегрузка: клиент повторит запрос
	}
	return nil
}

func (h *dnsHandler) resolve(conn core.UDPConn, msg []byte, dst *net.UDPAddr) {
	d, err := proxy.SOCKS5("tcp", h.proxyAddr, nil, &net.Dialer{Timeout: 5 * time.Second})
	if err != nil {
		return
	}
	c, err := d.Dial("tcp", dst.String())
	if err != nil {
		return
	}
	defer c.Close()
	c.SetDeadline(time.Now().Add(8 * time.Second))
	if _, err = c.Write(msg); err != nil {
		return
	}
	var n uint16
	if binary.Read(c, binary.BigEndian, &n) != nil {
		return
	}
	reply := make([]byte, n)
	if _, err = io.ReadFull(c, reply); err == nil {
		conn.WriteFrom(reply, dst)
	}
}
