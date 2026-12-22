package vlesscore

import (
	"context"
	"io"
	"net"

	xnet "github.com/xtls/xray-core/common/net"
	xraycore "github.com/xtls/xray-core/core"
)

// dialFunc открывает поток через VLESS. Не блокируется на сетевом соединении.
type dialFunc func(dest xnet.Destination) (net.Conn, error)

func xrayDialer(inst *xraycore.Instance) dialFunc {
	return func(dest xnet.Destination) (net.Conn, error) {
		return xraycore.Dial(context.Background(), inst, dest)
	}
}

type tcpHandler struct{ dial dialFunc }

func (h *tcpHandler) Handle(conn net.Conn, target *net.TCPAddr) error {
	out, err := h.dial(xnet.TCPDestination(xnet.IPAddress(target.IP), xnet.Port(target.Port)))
	if err != nil {
		return err
	}
	go relayTCP(conn, out)
	return nil
}

func relayTCP(local, remote net.Conn) {
	upDone := make(chan struct{})
	go func() {
		defer close(upDone)
		if _, err := io.Copy(remote, local); err != nil {
			_ = local.Close()
			_ = remote.Close()
		}
		// При EOF оставляем чтение ответа активным: cnc.Connection не поддерживает
		// независимый CloseWrite для Xray uplink.
	}()

	_, _ = io.Copy(local, remote)
	if c, ok := local.(interface{ CloseWrite() error }); ok {
		_ = c.CloseWrite()
	}
	select {
	case <-upDone:
	default:
	}
	_ = local.Close()
	_ = remote.Close()
}
