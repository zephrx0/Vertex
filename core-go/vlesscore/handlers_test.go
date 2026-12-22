package vlesscore

import (
	"bytes"
	"fmt"
	"io"
	"net"
	"testing"
	"time"
)

// fakeVLESS читает заголовок запроса, отвечает и возвращает данные обратно.
func fakeVLESS(t *testing.T) int {
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = l.Close() })
	go func() {
		for {
			c, err := l.Accept()
			if err != nil {
				return
			}
			go func() {
				defer c.Close()
				read := func(n int) []byte {
					b := make([]byte, n)
					_, _ = io.ReadFull(c, b)
					return b
				}
				head := read(18)    // версия, UUID, длина addons
				read(int(head[17])) // addons
				read(3)             // команда, порт
				switch read(1)[0] { // тип адреса
				case 1:
					read(4)
				case 2:
					read(int(read(1)[0]))
				case 3:
					read(16)
				}
				_, _ = c.Write([]byte{0, 0})
				_, _ = io.Copy(c, c)
			}()
		}
	}()
	return l.Addr().(*net.TCPAddr).Port
}

type replyConn struct{ got chan []byte }

func (c *replyConn) LocalAddr() *net.UDPAddr              { return &net.UDPAddr{} }
func (c *replyConn) ReceiveTo([]byte, *net.UDPAddr) error { return nil }
func (c *replyConn) Close() error                         { return nil }
func (c *replyConn) WriteFrom(b []byte, _ *net.UDPAddr) (int, error) {
	c.got <- append([]byte(nil), b...)
	return len(b), nil
}

func TestTrafficThroughXrayWithoutLocalProxy(t *testing.T) {
	port := fakeVLESS(t)
	cfg := fmt.Sprintf(`{"outbounds":[{"tag":"out","protocol":"vless","settings":{"vnext":[{"address":"127.0.0.1","port":%d,"users":[{"id":"b831381d-6324-4d53-ad4f-8cda48b30811","encryption":"none"}]}]},"streamSettings":{"network":"tcp","security":"none"}}]}`, port)
	if err := XrayStart(cfg); err != nil {
		t.Fatal(err)
	}
	defer XrayStop()
	dial := xrayDialer(instance)

	// TCP
	app, tun := net.Pipe()
	defer app.Close()
	th := &tcpHandler{dial: dial}
	if err := th.Handle(tun, &net.TCPAddr{IP: net.IPv4(93, 184, 216, 34), Port: 80}); err != nil {
		t.Fatal(err)
	}
	_ = app.SetDeadline(time.Now().Add(5 * time.Second))
	if _, err := app.Write([]byte("hello")); err != nil {
		t.Fatal(err)
	}
	got := make([]byte, 5)
	if _, err := io.ReadFull(app, got); err != nil || string(got) != "hello" {
		t.Fatalf("tcp echo: %q %v", got, err)
	}

	// UDP и DNS
	uh := newUDPHandler(dial, 5*time.Second)
	defer uh.closeAll()
	for _, p := range []int{443, 53} {
		conn := &replyConn{got: make(chan []byte, 4)}
		want := []byte("query-payload")
		if err := uh.ReceiveTo(conn, want, &net.UDPAddr{IP: net.IPv4(1, 1, 1, 1), Port: p}); err != nil {
			t.Fatal(err)
		}
		select {
		case b := <-conn.got:
			if !bytes.Equal(b, want) {
				t.Fatalf("port %d: %q", p, b)
			}
		case <-time.After(5 * time.Second):
			t.Fatalf("port %d: no reply", p)
		}
	}
}
