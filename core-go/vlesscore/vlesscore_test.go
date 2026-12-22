package vlesscore

import (
	"encoding/base64"
	"strings"
	"testing"

	xraycore "github.com/xtls/xray-core/core"
)

func TestBuildAndStartXrayConfigs(t *testing.T) {
	dummyPubKey := base64.RawURLEncoding.EncodeToString(make([]byte, 32))

	cases := []struct {
		name    string
		jsonCfg string
		wantErr bool
	}{
		{
			name: "tcp_reality_vision",
			jsonCfg: `{
				"log": {"loglevel": "warning"},
				"policy": {"levels": {"0": {"handshake": 10, "connIdle": 90, "uplinkOnly": 1, "downlinkOnly": 1, "bufferSize": 4}}},
				"outbounds": [{
					"tag": "vless-out", "protocol": "vless",
					"settings": {"vnext": [{"address": "example.com", "port": 443, "users": [{"id": "b831381d-6324-4d53-ad4f-8cda48b30811", "encryption": "none", "flow": "xtls-rprx-vision"}]}]},
					"streamSettings": {
						"network": "tcp", "security": "reality",
						"realitySettings": {"serverName": "www.microsoft.com", "fingerprint": "chrome", "publicKey": "` + dummyPubKey + `", "shortId": "a1b2", "spiderX": "/"}
					}
				}]
			}`,
		},
		{
			name: "grpc_reality_authority",
			jsonCfg: `{
				"outbounds": [{
					"tag": "vless-out", "protocol": "vless",
					"settings": {"vnext": [{"address": "example.com", "port": 443, "users": [{"id": "b831381d-6324-4d53-ad4f-8cda48b30811", "encryption": "none"}]}]},
					"streamSettings": {
						"network": "grpc", "security": "reality",
						"grpcSettings": {"serviceName": "gun-svc", "authority": "grpc.example.com", "multiMode": true},
						"realitySettings": {"serverName": "www.microsoft.com", "fingerprint": "safari", "publicKey": "` + dummyPubKey + `", "shortId": ""}
					}
				}]
			}`,
		},
		{
			name: "ws_tls_earlydata",
			jsonCfg: `{
				"outbounds": [{
					"tag": "vless-out", "protocol": "vless",
					"settings": {"vnext": [{"address": "example.com", "port": 443, "users": [{"id": "b831381d-6324-4d53-ad4f-8cda48b30811", "encryption": "none"}]}]},
					"streamSettings": {
						"network": "ws", "security": "tls",
						"wsSettings": {"path": "/vless?ed=2048", "headers": {"Host": "cdn.example.com"}},
						"tlsSettings": {"serverName": "cdn.example.com", "fingerprint": "ios", "alpn": ["http/1.1"]}
					}
				}]
			}`,
		},
		{
			name: "tcp_http_header_multihost",
			jsonCfg: `{
				"outbounds": [{
					"tag": "vless-out", "protocol": "vless",
					"settings": {"vnext": [{"address": "1.2.3.4", "port": 80, "users": [{"id": "b831381d-6324-4d53-ad4f-8cda48b30811", "encryption": "none"}]}]},
					"streamSettings": {
						"network": "tcp", "security": "none",
						"tcpSettings": {"header": {"type": "http", "request": {"path": ["/video"], "headers": {"Host": ["a.example.com", "b.example.com"]}}}}
					}
				}]
			}`,
		},
		{
			name: "ws_reality_rejected",
			jsonCfg: `{
				"outbounds": [{
					"tag": "vless-out", "protocol": "vless",
					"settings": {"vnext": [{"address": "example.com", "port": 443, "users": [{"id": "b831381d-6324-4d53-ad4f-8cda48b30811"}]}]},
					"streamSettings": {"network": "ws", "security": "reality", "realitySettings": {"publicKey": "` + dummyPubKey + `"}}
				}]
			}`,
			wantErr: true,
		},
		{
			name: "xhttp_rejected",
			jsonCfg: `{
				"outbounds": [{
					"tag": "vless-out", "protocol": "vless",
					"settings": {"vnext": [{"address": "example.com", "port": 443, "users": [{"id": "b831381d-6324-4d53-ad4f-8cda48b30811"}]}]},
					"streamSettings": {"network": "xhttp", "security": "reality", "realitySettings": {"publicKey": "` + dummyPubKey + `"}}
				}]
			}`,
			wantErr: true,
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			cfg, err := buildXrayConfig(tc.jsonCfg)
			if tc.wantErr {
				if err == nil {
					t.Fatalf("expected error for %s, got nil", tc.name)
				}
				return
			}
			if err != nil {
				t.Fatalf("buildXrayConfig failed: %v", err)
			}
			inst, err := xraycore.New(cfg)
			if err != nil {
				t.Fatalf("xraycore.New failed: %v", err)
			}
			if err := inst.Start(); err != nil {
				_ = inst.Close()
				t.Fatalf("inst.Start failed: %v", err)
			}
			if err := inst.Close(); err != nil {
				t.Fatalf("inst.Close failed: %v", err)
			}
		})
	}
}

func TestYamlToJsonAndMemoryBudget(t *testing.T) {
	SetMemoryBudget(14)
	SetMemoryBudget(36)
	rawYAML := `proxies:
  - {name: "DE: 01", type: vless, server: 1.1.1.1, port: 443}
`
	out := YamlToJson(rawYAML)
	if !strings.Contains(out, `"DE: 01"`) {
		t.Fatalf("unexpected YamlToJson output: %s", out)
	}
}
