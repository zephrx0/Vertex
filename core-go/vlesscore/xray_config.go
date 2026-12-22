package vlesscore

import (
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"sort"
	"strconv"
	"strings"

	"github.com/xtls/xray-core/app/dispatcher"
	applog "github.com/xtls/xray-core/app/log"
	"github.com/xtls/xray-core/app/policy"
	"github.com/xtls/xray-core/app/proxyman"
	_ "github.com/xtls/xray-core/app/proxyman/inbound"
	_ "github.com/xtls/xray-core/app/proxyman/outbound"
	clog "github.com/xtls/xray-core/common/log"
	xnet "github.com/xtls/xray-core/common/net"
	"github.com/xtls/xray-core/common/protocol"
	"github.com/xtls/xray-core/common/serial"
	"github.com/xtls/xray-core/common/uuid"
	core "github.com/xtls/xray-core/core"
	"github.com/xtls/xray-core/proxy/socks"
	"github.com/xtls/xray-core/proxy/vless"
	vlessoutbound "github.com/xtls/xray-core/proxy/vless/outbound"
	"github.com/xtls/xray-core/transport/internet"
	"github.com/xtls/xray-core/transport/internet/grpc"
	httpheader "github.com/xtls/xray-core/transport/internet/headers/http"
	_ "github.com/xtls/xray-core/transport/internet/headers/noop"
	"github.com/xtls/xray-core/transport/internet/http"
	"github.com/xtls/xray-core/transport/internet/reality"
	_ "github.com/xtls/xray-core/transport/internet/tagged/taggedimpl"
	"github.com/xtls/xray-core/transport/internet/tcp"
	"github.com/xtls/xray-core/transport/internet/tls"
	_ "github.com/xtls/xray-core/transport/internet/udp"
	"github.com/xtls/xray-core/transport/internet/websocket"
)

type liteConfig struct {
	Log       *liteLog        `json:"log"`
	Policy    *litePolicyRoot `json:"policy"`
	Inbounds  []liteInbound   `json:"inbounds"`
	Outbounds []liteOutbound  `json:"outbounds"`
}

type liteLog struct {
	LogLevel string `json:"loglevel"`
}

type litePolicyRoot struct {
	Levels map[string]*liteLevelPolicy `json:"levels"`
}

type liteLevelPolicy struct {
	Handshake    *uint32 `json:"handshake"`
	ConnIdle     *uint32 `json:"connIdle"`
	UplinkOnly   *uint32 `json:"uplinkOnly"`
	DownlinkOnly *uint32 `json:"downlinkOnly"`
	BufferSize   *int32  `json:"bufferSize"`
}

type liteInbound struct {
	Tag      string            `json:"tag"`
	Listen   string            `json:"listen"`
	Port     uint32            `json:"port"`
	Protocol string            `json:"protocol"`
	Settings liteSocksSettings `json:"settings"`
}

type liteSocksSettings struct {
	UDP  bool   `json:"udp"`
	Auth string `json:"auth"`
}

type liteOutbound struct {
	Tag            string             `json:"tag"`
	Protocol       string             `json:"protocol"`
	Settings       liteVlessSettings  `json:"settings"`
	StreamSettings *liteStreamSetting `json:"streamSettings"`
}

type liteVlessSettings struct {
	Vnext []liteVnext `json:"vnext"`
}

type liteVnext struct {
	Address string          `json:"address"`
	Port    uint32          `json:"port"`
	Users   []liteVlessUser `json:"users"`
}

type liteVlessUser struct {
	ID         string `json:"id"`
	Encryption string `json:"encryption"`
	Flow       string `json:"flow"`
}

type liteStreamSetting struct {
	Network         string               `json:"network"`
	Security        string               `json:"security"`
	WSSettings      *liteWSSettings      `json:"wsSettings"`
	GRPCSettings    *liteGRPCSettings    `json:"grpcSettings"`
	HTTPSettings    *liteHTTPSettings    `json:"httpSettings"`
	TCPSettings     *liteTCPSettings     `json:"tcpSettings"`
	TLSSettings     *liteTLSSettings     `json:"tlsSettings"`
	RealitySettings *liteRealitySettings `json:"realitySettings"`
}

type liteWSSettings struct {
	Path    string            `json:"path"`
	Headers map[string]string `json:"headers"`
}

type liteGRPCSettings struct {
	ServiceName string `json:"serviceName"`
	MultiMode   bool   `json:"multiMode"`
}

type liteHTTPSettings struct {
	Path string   `json:"path"`
	Host []string `json:"host"`
}

type liteTCPSettings struct {
	Header *liteTCPHeader `json:"header"`
}

type liteTCPHeader struct {
	Type    string              `json:"type"`
	Request *liteTCPHTTPRequest `json:"request"`
}

type liteTCPHTTPRequest struct {
	Path    []string            `json:"path"`
	Headers map[string][]string `json:"headers"`
}

type liteTLSSettings struct {
	AllowInsecure bool     `json:"allowInsecure"`
	ServerName    string   `json:"serverName"`
	Fingerprint   string   `json:"fingerprint"`
	ALPN          []string `json:"alpn"`
}

type liteRealitySettings struct {
	ServerName  string `json:"serverName"`
	Fingerprint string `json:"fingerprint"`
	PublicKey   string `json:"publicKey"`
	ShortId     string `json:"shortId"`
	SpiderX     string `json:"spiderX"`
}

func buildXrayConfig(rawJSON string) (*core.Config, error) {
	var cfg liteConfig
	if err := json.Unmarshal([]byte(rawJSON), &cfg); err != nil {
		return nil, fmt.Errorf("invalid xray json: %w", err)
	}

	severity := clog.Severity_Warning
	if cfg.Log != nil {
		switch strings.ToLower(cfg.Log.LogLevel) {
		case "debug":
			severity = clog.Severity_Debug
		case "info":
			severity = clog.Severity_Info
		case "error":
			severity = clog.Severity_Error
		}
	}
	logCfg := &applog.Config{
		AccessLogType: applog.LogType_None,
		ErrorLogType:  applog.LogType_Console,
		ErrorLogLevel: severity,
	}

	apps := []*serial.TypedMessage{
		serial.ToTypedMessage(logCfg),
		serial.ToTypedMessage(&dispatcher.Config{}),
		serial.ToTypedMessage(&proxyman.InboundConfig{}),
		serial.ToTypedMessage(&proxyman.OutboundConfig{}),
	}

	if cfg.Policy != nil && len(cfg.Policy.Levels) > 0 {
		levels := make(map[uint32]*policy.Policy, len(cfg.Policy.Levels))
		for k, lp := range cfg.Policy.Levels {
			if lp == nil {
				continue
			}
			lvl, err := strconv.ParseUint(k, 10, 32)
			if err != nil {
				continue
			}
			to := &policy.Policy_Timeout{}
			if lp.Handshake != nil {
				to.Handshake = &policy.Second{Value: *lp.Handshake}
			}
			if lp.ConnIdle != nil {
				to.ConnectionIdle = &policy.Second{Value: *lp.ConnIdle}
			}
			if lp.UplinkOnly != nil {
				to.UplinkOnly = &policy.Second{Value: *lp.UplinkOnly}
			}
			if lp.DownlinkOnly != nil {
				to.DownlinkOnly = &policy.Second{Value: *lp.DownlinkOnly}
			}
			pol := &policy.Policy{Timeout: to}
			if lp.BufferSize != nil {
				bs := int32(-1)
				if *lp.BufferSize >= 0 {
					bs = (*lp.BufferSize) * 1024
				}
				pol.Buffer = &policy.Policy_Buffer{Connection: bs}
			}
			levels[uint32(lvl)] = pol
		}
		apps = append(apps, serial.ToTypedMessage(&policy.Config{Level: levels}))
	}

	var inbounds []*core.InboundHandlerConfig
	for _, inb := range cfg.Inbounds {
		if strings.ToLower(inb.Protocol) != "socks" {
			return nil, fmt.Errorf("unsupported inbound protocol: %s", inb.Protocol)
		}
		listenIP := inb.Listen
		if listenIP == "" {
			listenIP = "127.0.0.1"
		}
		port := inb.Port
		if port == 0 {
			port = 10808
		}
		receiver := &proxyman.ReceiverConfig{
			Listen: xnet.NewIPOrDomain(xnet.ParseAddress(listenIP)),
			PortList: &xnet.PortList{
				Range: []*xnet.PortRange{{From: port, To: port}},
			},
		}
		socksCfg := &socks.ServerConfig{
			AuthType:   socks.AuthType_NO_AUTH,
			UdpEnabled: inb.Settings.UDP,
		}
		inbounds = append(inbounds, &core.InboundHandlerConfig{
			Tag:              inb.Tag,
			ReceiverSettings: serial.ToTypedMessage(receiver),
			ProxySettings:    serial.ToTypedMessage(socksCfg),
		})
	}
	if len(inbounds) == 0 {
		return nil, errors.New("xray config has no inbounds")
	}

	var outbounds []*core.OutboundHandlerConfig
	for _, out := range cfg.Outbounds {
		if strings.ToLower(out.Protocol) != "vless" {
			return nil, fmt.Errorf("unsupported outbound protocol: %s", out.Protocol)
		}
		if len(out.Settings.Vnext) == 0 {
			return nil, errors.New("vless vnext is empty")
		}
		vlessCfg := &vlessoutbound.Config{
			Vnext: make([]*protocol.ServerEndpoint, 0, len(out.Settings.Vnext)),
		}
		for _, vn := range out.Settings.Vnext {
			addr := strings.TrimSpace(vn.Address)
			if addr == "" || vn.Port == 0 || vn.Port > 65535 {
				return nil, fmt.Errorf("invalid server endpoint %s:%d", addr, vn.Port)
			}
			if len(vn.Users) == 0 {
				return nil, errors.New("vless users is empty")
			}
			ep := &protocol.ServerEndpoint{
				Address: xnet.NewIPOrDomain(xnet.ParseAddress(addr)),
				Port:    vn.Port,
				User:    make([]*protocol.User, 0, len(vn.Users)),
			}
			for _, usr := range vn.Users {
				parsedUUID, err := uuid.ParseString(strings.TrimSpace(usr.ID))
				if err != nil {
					return nil, fmt.Errorf("invalid VLESS UUID: %w", err)
				}
				enc := strings.TrimSpace(usr.Encryption)
				if enc == "" {
					enc = "none"
				}
				flow := strings.TrimSpace(usr.Flow)
				switch flow {
				case "", vless.XRV, vless.XRV + "-udp443":
				default:
					return nil, fmt.Errorf("unsupported VLESS flow: %s", flow)
				}
				acc := &vless.Account{
					Id:         parsedUUID.String(),
					Encryption: enc,
					Flow:       flow,
				}
				ep.User = append(ep.User, &protocol.User{
					Account: serial.ToTypedMessage(acc),
				})
			}
			vlessCfg.Vnext = append(vlessCfg.Vnext, ep)
		}

		streamCfg, err := buildStreamConfig(out.StreamSettings)
		if err != nil {
			return nil, err
		}
		sender := &proxyman.SenderConfig{
			StreamSettings: streamCfg,
		}
		outbounds = append(outbounds, &core.OutboundHandlerConfig{
			Tag:            out.Tag,
			SenderSettings: serial.ToTypedMessage(sender),
			ProxySettings:  serial.ToTypedMessage(vlessCfg),
		})
	}
	if len(outbounds) == 0 {
		return nil, errors.New("xray config has no outbounds")
	}

	return &core.Config{
		App:      apps,
		Inbound:  inbounds,
		Outbound: outbounds,
	}, nil
}

func buildStreamConfig(s *liteStreamSetting) (*internet.StreamConfig, error) {
	if s == nil {
		return &internet.StreamConfig{ProtocolName: "tcp"}, nil
	}

	var protoName string
	switch strings.ToLower(strings.TrimSpace(s.Network)) {
	case "", "tcp":
		protoName = "tcp"
	case "ws", "websocket":
		protoName = "websocket"
	case "grpc", "gun":
		protoName = "grpc"
	case "h2", "http":
		protoName = "http"
	default:
		return nil, fmt.Errorf("транспорт %s не поддерживается ядром Xray 1.8.3 (выберите grpc, ws или tcp)", s.Network)
	}

	sc := &internet.StreamConfig{
		ProtocolName: protoName,
	}

	switch strings.ToLower(strings.TrimSpace(s.Security)) {
	case "", "none":
	case "tls":
		tc := &tls.Config{}
		if s.TLSSettings != nil {
			tc.AllowInsecure = s.TLSSettings.AllowInsecure
			tc.ServerName = strings.TrimSpace(s.TLSSettings.ServerName)
			if len(s.TLSSettings.ALPN) > 0 {
				tc.NextProtocol = s.TLSSettings.ALPN
			}
			fp := strings.ToLower(strings.TrimSpace(s.TLSSettings.Fingerprint))
			if fp != "" {
				if tls.GetFingerprint(fp) == nil {
					fp = "chrome"
				}
				tc.Fingerprint = fp
			}
		}
		tm := serial.ToTypedMessage(tc)
		sc.SecuritySettings = append(sc.SecuritySettings, tm)
		sc.SecurityType = tm.Type

	case "reality":
		if protoName != "tcp" && protoName != "http" && protoName != "grpc" {
			return nil, fmt.Errorf("REALITY не поддерживает транспорт %s", protoName)
		}
		if s.RealitySettings == nil {
			return nil, errors.New("отсутствуют настройки REALITY")
		}
		rc, err := buildRealityConfig(s.RealitySettings)
		if err != nil {
			return nil, err
		}
		tm := serial.ToTypedMessage(rc)
		sc.SecuritySettings = append(sc.SecuritySettings, tm)
		sc.SecurityType = tm.Type

	default:
		return nil, fmt.Errorf("неизвестный тип безопасности: %s", s.Security)
	}

	if protoName == "websocket" && s.WSSettings != nil {
		wsPath := s.WSSettings.Path
		if wsPath == "" {
			wsPath = "/"
		}
		var ed uint32
		if u, err := url.Parse(wsPath); err == nil {
			if q := u.Query(); q.Get("ed") != "" {
				if parsedEd, convErr := strconv.Atoi(q.Get("ed")); convErr == nil && parsedEd > 0 {
					ed = uint32(parsedEd)
				}
				q.Del("ed")
				u.RawQuery = q.Encode()
				wsPath = u.String()
			}
		}
		var headers []*websocket.Header
		for k, v := range s.WSSettings.Headers {
			if v != "" {
				headers = append(headers, &websocket.Header{Key: k, Value: v})
			}
		}
		wsCfg := &websocket.Config{
			Path:   wsPath,
			Header: headers,
			Ed:     ed,
		}
		sc.TransportSettings = append(sc.TransportSettings, &internet.TransportConfig{
			ProtocolName: "websocket",
			Settings:     serial.ToTypedMessage(wsCfg),
		})
	} else if protoName == "grpc" && s.GRPCSettings != nil {
		grpcCfg := &grpc.Config{
			ServiceName: s.GRPCSettings.ServiceName,
			MultiMode:   s.GRPCSettings.MultiMode,
		}
		sc.TransportSettings = append(sc.TransportSettings, &internet.TransportConfig{
			ProtocolName: "grpc",
			Settings:     serial.ToTypedMessage(grpcCfg),
		})
	} else if protoName == "http" && s.HTTPSettings != nil {
		p := s.HTTPSettings.Path
		if p == "" {
			p = "/"
		}
		httpCfg := &http.Config{
			Path: p,
			Host: s.HTTPSettings.Host,
		}
		sc.TransportSettings = append(sc.TransportSettings, &internet.TransportConfig{
			ProtocolName: "http",
			Settings:     serial.ToTypedMessage(httpCfg),
		})
	} else if protoName == "tcp" && s.TCPSettings != nil && s.TCPSettings.Header != nil &&
		strings.ToLower(s.TCPSettings.Header.Type) == "http" {
		tcpCfg := buildHTTPHeaderTCPConfig(s.TCPSettings.Header.Request)
		sc.TransportSettings = append(sc.TransportSettings, &internet.TransportConfig{
			ProtocolName: "tcp",
			Settings:     serial.ToTypedMessage(tcpCfg),
		})
	}

	return sc, nil
}

func decodeBase64Key(raw string) ([]byte, error) {
	cleaned := strings.TrimRight(strings.TrimSpace(raw), "=")
	if b, err := base64.RawURLEncoding.DecodeString(cleaned); err == nil {
		return b, nil
	}
	return base64.RawStdEncoding.DecodeString(cleaned)
}

func buildRealityConfig(r *liteRealitySettings) (*reality.Config, error) {
	fp := strings.ToLower(strings.TrimSpace(r.Fingerprint))
	if fp == "" || fp == "hellogolang" || tls.GetFingerprint(fp) == nil {
		fp = "chrome"
	}
	pbk, err := decodeBase64Key(r.PublicKey)
	if err != nil || len(pbk) != 32 {
		return nil, errors.New("некорректный REALITY public key (pbk)")
	}
	sidRaw := strings.TrimSpace(r.ShortId)
	if len(sidRaw)%2 == 1 {
		sidRaw = "0" + sidRaw
	}
	if len(sidRaw) > 16 {
		return nil, errors.New("некорректный REALITY shortId (sid)")
	}
	shortID := make([]byte, 8)
	if sidRaw != "" {
		if _, err := hex.Decode(shortID, []byte(sidRaw)); err != nil {
			return nil, errors.New("некорректный hex в REALITY shortId (sid)")
		}
	}

	spx := strings.TrimSpace(r.SpiderX)
	if spx == "" || spx[0] != '/' {
		spx = "/"
	}
	spiderY := make([]int64, 10)
	if u, err := url.Parse(spx); err == nil {
		q := u.Query()
		parseParam := func(param string, idx int) {
			if val := q.Get(param); val != "" {
				parts := strings.Split(val, "-")
				if len(parts) == 1 {
					v, _ := strconv.ParseInt(parts[0], 10, 64)
					spiderY[idx], spiderY[idx+1] = v, v
				} else {
					spiderY[idx], _ = strconv.ParseInt(parts[0], 10, 64)
					spiderY[idx+1], _ = strconv.ParseInt(parts[1], 10, 64)
				}
			}
			q.Del(param)
		}
		parseParam("p", 0)
		parseParam("c", 2)
		parseParam("t", 4)
		parseParam("i", 6)
		parseParam("r", 8)
		u.RawQuery = q.Encode()
		spx = u.String()
	}

	return &reality.Config{
		Fingerprint: fp,
		ServerName:  strings.TrimSpace(r.ServerName),
		PublicKey:   pbk,
		ShortId:     shortID,
		SpiderX:     spx,
		SpiderY:     spiderY,
	}, nil
}

func buildHTTPHeaderTCPConfig(req *liteTCPHTTPRequest) *tcp.Config {
	uris := []string{"/"}
	var headers []*httpheader.Header
	if req != nil {
		if len(req.Path) > 0 {
			uris = req.Path
		}
		if len(req.Headers) > 0 {
			keys := make([]string, 0, len(req.Headers))
			for k := range req.Headers {
				keys = append(keys, k)
			}
			sort.Strings(keys)
			for _, k := range keys {
				headers = append(headers, &httpheader.Header{
					Name:  k,
					Value: req.Headers[k],
				})
			}
		}
	}
	if len(headers) == 0 {
		headers = []*httpheader.Header{
			{Name: "Host", Value: []string{"www.bing.com"}},
			{Name: "Connection", Value: []string{"keep-alive"}},
		}
	}
	authCfg := &httpheader.Config{
		Request: &httpheader.RequestConfig{
			Uri:    uris,
			Header: headers,
		},
		Response: &httpheader.ResponseConfig{
			Header: []*httpheader.Header{
				{Name: "Content-Type", Value: []string{"application/octet-stream"}},
				{Name: "Transfer-Encoding", Value: []string{"chunked"}},
				{Name: "Connection", Value: []string{"keep-alive"}},
			},
		},
	}
	return &tcp.Config{
		HeaderSettings: serial.ToTypedMessage(authCfg),
	}
}
