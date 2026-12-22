# Agent instructions for Vertex

## Product and target

This repository is Vertex: a lightweight iOS VLESS client. The deployment target
is iOS 12.0, and device builds are arm64. Keep iPhone 5s / iOS 12.5.x constraints
in mind. The app is UIKit; the system VPN runs in a Packet Tunnel app extension.
The canonical user-facing overview is `README.md`.

## Architecture map

- `VlessApp/` owns the UI, profile parsing, QR import, subscription HTTP requests,
  HWID settings and `NETunnelProviderManager` setup.
- `VlessApp/VlessConfig.swift` defines `VlessProfile` and importers for VLESS URI,
  base64, Clash/Mihomo YAML and Xray/Sing-box JSON.
- `VlessApp/ServerStore.swift` is compiled into both targets. Shared state lives
  in App Group `group.vless.shared`; never replace that identifier casually.
- `VlessPacketTunnel/PacketTunnelProvider.swift` applies network settings,
  starts Xray and lwIP, runs the packet pump and records tunnel errors/phases.
- `core-go/vlesscore/vlesscore.go` exports the Go API consumed by gomobile.
- `.github/workflows/build.yml` is the canonical IPA build and fake-sign flow.

Packet path:

```text
NEPacketTunnelFlow → TunInput → go-tun2socks/lwIP → core.Dial
                   → Xray VLESS outbound → remote server
```

No local proxy port is opened; do not add Xray inbounds.

```text
```

The return path writes lwIP packets into `NEPacketTunnelFlow`. Preserve this
userspace design. Do not introduce a file-based TUN, private KVC tricks, or a
second network stack without replacing and verifying the complete packet path.

## Compatibility and implementation rules

1. Keep all Swift APIs available on iOS 12, or guard newer APIs with
   `#available`. Do not migrate the UI to SwiftUI or add a large UI dependency.
2. Keep the extension and app bundle IDs paired:
   `com.zephrx0.vlesslite` and
   `com.zephrx0.vlesslite.packet-tunnel`. Keep the Packet Tunnel extension
   principal class and App Group entitlements in sync with `project.yml`.
3. `VlessConfig.swift` and `ServerStore.swift` are shared by both Xcode targets.
   Avoid UIKit imports in these shared files.
4. In `xrayConfig(for:)`, preserve profile UUID, address, port, security, SNI,
   Reality public key/short ID, fingerprint, network, path/service name and flow.
   Reality Vision is only the fallback for Reality over TCP.
5. The Go imports in `vlesscore.go` are intentionally selective for the legacy
   extension. Do not restore `main/distro/all` without measuring the resulting
   device memory. Current core versions are Xray-core 1.8.3 and go-tun2socks
   1.16.11; registered transports are listed in `README.md`.
6. `debug.SetMemoryLimit(8 << 20)` limits Go-managed memory, not total process
   memory. Avoid assuming it prevents iOS jetsam kills. Keep packet writes
   ordered and bounded: `FlowPacketSink.writePacket` uses a serial synchronous
   write specifically to avoid an unbounded closure queue under browser load.
7. Keep VPN stage/error persistence in the App Group. Update phase names in both
   `PacketTunnelProvider.swift` and `MainViewController.swift` if they change.
   The main screen must show the last useful reason when a connection stops.
8. Subscription requests use `Happ/6.6.0/ios` and send device headers while
   the HWID toggle is enabled (on by default). HWID is a stable generated UUID, not a hardware
   serial. Never write full subscription URLs, UUIDs, HWID values or credentials
   to logs, alerts or documentation.
9. The ping button currently measures TCP connection setup to the selected
   server. Do not describe it as a successful VLESS handshake unless it is
   changed to perform and verify that handshake.
10. Keep user-visible strings in Russian and preserve small-screen layout. Keep
    long tunnel errors readable on the 4-inch iPhone 5/5s display.

## Build and artifact handling

- The workflow uses Go 1.20.14 on macOS 15 (never newer: Go 1.21+ dropped iOS 12), runs `scripts/build-core.sh`, generates
  the Xcode project and creates a fake-signed jailbreak IPA with `ldid`.
- Current app version is 2.4.1, build 17. When changing it, update both app and
  extension `Info.plist` files, the IPA filename and artifact name together.
- Current workflow artifact is `vertex-2.4.1-ipa`, containing `vertex_v2.4.1.ipa`.
  Download the artifact from the run for the current commit; do not reuse an IPA
  from an earlier run or an older artifact with the generic historical name.
- After a successful workflow, verify both app and extension executables are in
  `Payload`, inspect app/extension bundle IDs and version/build, and compare the
  downloaded IPA hash with the copy placed on Desktop.
- CI proves the build and packaging steps only. Do not claim the VPN works on a
  device unless it has been tried on a compatible iPhone and server profile.

## Editing discipline

- Read the relevant code and current workflow before changing behavior.
- Keep changes focused on the user's requested behavior; explain material
  runtime limits honestly.
- Do not commit downloaded IPA files, generated Xcode projects, or build output.
- Preserve useful failure context rather than converting a provider failure to
  a generic “Disconnected” state.
