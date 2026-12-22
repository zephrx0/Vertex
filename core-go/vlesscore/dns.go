package vlesscore

import (
	"encoding/binary"
	"io"
	"net"
	"sync"
	"time"

	"github.com/eycorsican/go-tun2socks/core"
	xnet "github.com/xtls/xray-core/common/net"
)

const (
	maxDNSPacketSize = 4096
	maxUDPStreams    = 96
	udpReadBuffer    = 65535
)

type udpStream struct {
	conn  net.Conn
	queue chan []byte
}

type udpSession struct {
	timer   *time.Timer
	streams map[string]*udpStream
	queries int // DNS-запросы в работе
	closing bool
	writers int
	cond    *sync.Cond
}

// udpHandler: UDP/53 идёт по TCP через VLESS, остальной UDP — потоками Xray.
type udpHandler struct {
	dial    dialFunc
	timeout time.Duration
	slots   chan struct{}

	mu       sync.Mutex
	sessions map[core.UDPConn]*udpSession
	streams  int
	closed   bool
}

func newUDPHandler(dial dialFunc, timeout time.Duration) *udpHandler {
	return &udpHandler{
		dial:     dial,
		timeout:  timeout,
		slots:    make(chan struct{}, 24),
		sessions: make(map[core.UDPConn]*udpSession),
	}
}

// sessionLocked возвращает сессию и продлевает её жизнь.
func (h *udpHandler) sessionLocked(conn core.UDPConn) *udpSession {
	s := h.sessions[conn]
	if s == nil {
		s = &udpSession{streams: make(map[string]*udpStream)}
		s.cond = sync.NewCond(&h.mu)
		s.timer = time.AfterFunc(h.timeout, func() { h.drop(conn) })
		h.sessions[conn] = s
	} else {
		s.timer.Reset(h.timeout)
	}
	return s
}

func (h *udpHandler) releaseLocked(s *udpSession) {
	s.timer.Stop()
	s.closing = true
	for s.writers > 0 {
		s.cond.Wait()
	}
	for _, st := range s.streams {
		close(st.queue)
		_ = st.conn.Close()
		h.streams--
	}
	s.streams = nil
}

// writeFrom pins the lwIP UDP socket until the C-backed write has returned.
func (h *udpHandler) writeFrom(conn core.UDPConn, s *udpSession, packet []byte, addr *net.UDPAddr) error {
	h.mu.Lock()
	if s.closing || h.sessions[conn] != s {
		h.mu.Unlock()
		return io.ErrClosedPipe
	}
	s.writers++
	h.mu.Unlock()
	_, err := conn.WriteFrom(packet, addr)
	h.mu.Lock()
	s.writers--
	if s.writers == 0 {
		s.cond.Broadcast()
	}
	h.mu.Unlock()
	return err
}

// removeStream убирает сломанный поток, чтобы следующая датаграмма открыла новый.
// Повторные вызовы и вызовы после закрытия сессии ничего не делают.
func (h *udpHandler) removeStream(s *udpSession, key string, st *udpStream) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if s.streams[key] != st {
		return
	}
	delete(s.streams, key)
	close(st.queue)
	_ = st.conn.Close()
	h.streams--
}

func (h *udpHandler) drop(conn core.UDPConn) {
	h.mu.Lock()
	s := h.sessions[conn]
	if s == nil {
		h.mu.Unlock()
		return
	}
	delete(h.sessions, conn)
	h.releaseLocked(s)
	h.mu.Unlock()
	_ = conn.Close()
}

func (h *udpHandler) closeAll() {
	h.mu.Lock()
	h.closed = true
	conns := make([]core.UDPConn, 0, len(h.sessions))
	for c, s := range h.sessions {
		h.releaseLocked(s)
		conns = append(conns, c)
	}
	h.sessions = make(map[core.UDPConn]*udpSession)
	h.mu.Unlock()
	for _, c := range conns {
		_ = c.Close()
	}
}

func (h *udpHandler) Connect(conn core.UDPConn, target *net.UDPAddr) error {
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.closed {
		return io.ErrClosedPipe
	}
	h.sessionLocked(conn)
	return nil
}

// ReceiveTo вызывается из lwIP и не должен блокироваться.
func (h *udpHandler) ReceiveTo(conn core.UDPConn, data []byte, addr *net.UDPAddr) error {
	if addr == nil || len(data) == 0 {
		return nil
	}
	dst := &net.UDPAddr{IP: append(net.IP(nil), addr.IP...), Port: addr.Port}
	payload := append([]byte(nil), data...)

	h.mu.Lock()
	defer h.mu.Unlock()
	if h.closed {
		return nil
	}
	s := h.sessionLocked(conn)

	if dst.Port == 53 {
		if len(payload) > maxDNSPacketSize {
			return nil
		}
		select {
		case h.slots <- struct{}{}:
			s.queries++
			go h.resolve(conn, s, payload, dst)
		default:
		}
		return nil
	}

	key := dst.String()
	st := s.streams[key]
	if st == nil {
		if h.streams >= maxUDPStreams {
			return nil
		}
		out, err := h.dial(xnet.UDPDestination(xnet.IPAddress(dst.IP), xnet.Port(dst.Port)))
		if err != nil {
			return err
		}
		st = &udpStream{conn: out, queue: make(chan []byte, 32)}
		s.streams[key] = st
		h.streams++
		go func() {
			for p := range st.queue {
				if _, err := st.conn.Write(p); err != nil {
					h.removeStream(s, key, st)
					return
				}
			}
		}()
		go h.readReplies(conn, s, key, st, dst)
	}
	select {
	case st.queue <- payload:
	default: // очередь полна: для UDP потеря допустима
	}
	return nil
}

func (h *udpHandler) readReplies(conn core.UDPConn, owner *udpSession, key string, st *udpStream, from *net.UDPAddr) {
	defer h.removeStream(owner, key, st)
	buf := make([]byte, udpReadBuffer)
	for {
		n, err := st.conn.Read(buf)
		if err != nil {
			return
		}
		h.mu.Lock()
		s := h.sessions[conn]
		if s != nil {
			s.timer.Reset(h.timeout)
		}
		h.mu.Unlock()
		if s == nil {
			return
		}
		if err := h.writeFrom(conn, s, buf[:n], from); err != nil {
			return
		}
	}
}

func (h *udpHandler) resolve(conn core.UDPConn, s *udpSession, query []byte, dst *net.UDPAddr) {
	defer func() {
		<-h.slots
		h.mu.Lock()
		s.queries--
		// Сокет только для DNS можно закрыть почти сразу.
		if h.sessions[conn] == s && s.queries == 0 && len(s.streams) == 0 {
			s.timer.Reset(500 * time.Millisecond)
		}
		h.mu.Unlock()
	}()

	c, err := h.dial(xnet.TCPDestination(xnet.IPAddress(dst.IP), 53))
	if err != nil {
		return
	}
	defer c.Close()
	// SetDeadline у соединений Xray не работает, поэтому закрываем по таймеру.
	timer := time.AfterFunc(6*time.Second, func() { _ = c.Close() })
	defer timer.Stop()

	msg := make([]byte, 2+len(query))
	binary.BigEndian.PutUint16(msg, uint16(len(query)))
	copy(msg[2:], query)
	if _, err = c.Write(msg); err != nil {
		return
	}
	var n uint16
	if err = binary.Read(c, binary.BigEndian, &n); err != nil || n == 0 || int(n) > maxDNSPacketSize {
		return
	}
	reply := make([]byte, int(n))
	if _, err = io.ReadFull(c, reply); err == nil {
		_ = h.writeFrom(conn, s, reply, dst)
	}
}
