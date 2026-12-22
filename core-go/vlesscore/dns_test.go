package vlesscore

import (
	"errors"
	"net"
	"sync"
	"testing"
	"time"

	"github.com/eycorsican/go-tun2socks/core"
	xnet "github.com/xtls/xray-core/common/net"
)

type stubUDPConn struct{ core.UDPConn }

func (stubUDPConn) WriteFrom(b []byte, _ *net.UDPAddr) (int, error) { return len(b), nil }
func (stubUDPConn) Close() error                                    { return nil }

// brokenConn: Write всегда падает, Read ждёт закрытия.
type brokenConn struct {
	net.Conn
	once sync.Once
	done chan struct{}
}

func (c *brokenConn) Write([]byte) (int, error) { return 0, errors.New("write failed") }
func (c *brokenConn) Read([]byte) (int, error) {
	<-c.done
	return 0, errors.New("closed")
}
func (c *brokenConn) Close() error {
	c.once.Do(func() { close(c.done) })
	return nil
}

func waitNoStreams(t *testing.T, h *udpHandler) {
	t.Helper()
	deadline := time.Now().Add(2 * time.Second)
	for {
		h.mu.Lock()
		n := h.streams
		h.mu.Unlock()
		if n == 0 {
			return
		}
		if time.Now().After(deadline) {
			t.Fatalf("broken stream was not removed, streams=%d", n)
		}
		time.Sleep(5 * time.Millisecond)
	}
}

func checkRedial(t *testing.T, dial func() net.Conn) {
	t.Helper()
	dials := 0
	h := newUDPHandler(func(xnet.Destination) (net.Conn, error) {
		dials++
		return dial(), nil
	}, time.Minute)
	defer h.closeAll()

	conn := &stubUDPConn{}
	dst := &net.UDPAddr{IP: net.IPv4(192, 0, 2, 1), Port: 4000}
	for i := 1; i <= 2; i++ {
		if err := h.ReceiveTo(conn, []byte("x"), dst); err != nil {
			t.Fatal(err)
		}
		waitNoStreams(t, h)
		if dials != i {
			t.Fatalf("dials=%d, want %d", dials, i)
		}
	}
}

func TestUDPStreamRemovedAfterWriteError(t *testing.T) {
	checkRedial(t, func() net.Conn { return &brokenConn{done: make(chan struct{})} })
}

func TestUDPStreamRemovedAfterReadError(t *testing.T) {
	checkRedial(t, func() net.Conn {
		local, remote := net.Pipe()
		_ = remote.Close()
		return local
	})
}
