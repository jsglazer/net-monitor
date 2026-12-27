# net-monitor

[![GitHub release](https://img.shields.io/github/v/release/jsglazer/net-monitor?logo=github)](https://github.com/jsglazer/net-monitor/releases) [![Swift](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)](https://swift.org) [![License](https://img.shields.io/badge/License-MIT-blue.svg)](https://github.com/jsglazer/net-monitor/blob/main/LICENSE) [![Made with Claude](https://img.shields.io/badge/Made_with-Claude-D97756?logo=anthropic)](https://claude.ai) [![CI](https://github.com/jsglazer/net-monitor/actions/workflows/ci.yml/badge.svg)](https://github.com/jsglazer/net-monitor/actions/workflows/ci.yml) [![CodeQL](https://github.com/jsglazer/net-monitor/actions/workflows/codeql.yml/badge.svg)](https://github.com/jsglazer/net-monitor/actions/workflows/codeql.yml) [![OpenSSF Scorecard](https://api.scorecard.dev/projects/github.com/jsglazer/net-monitor/badge)](https://securityscorecards.dev/viewer/?uri=github.com/jsglazer/net-monitor)

A read-only macOS monitor for a UniFi home network: a live map of the gateway, switches, access points and every client.

It answers three questions quickly: which clients are on a given switch or access point, what lies between the gateway and a device, and how long a client has been connected.

## Features

- **A map that stays put.** The network is drawn from left to right, with each switch's or access point's clients beside it. Zoom in to go from status colours to names, then to addresses and bandwidth. Drag anything where you want it, or drag a box around several devices and move them together. Nothing rearranges itself; Tidy does. It fits the map to the window's shape without crossing links, and leaves the nodes you placed by hand alone; Tidy All moves those too. Infrastructure you have removed from UniFi stays until you choose Forget in the Info pane.
- **Status you can trust.** UniFi's status is checked against the app's own ping. Green is up, red is an always-on device that is down, grey is any other device that is away, and amber means UniFi and ping disagree. If the gateway can't be reached, you see the last known state with its age, not a wall of red.
- **One switch at a time.** Choose a switch or access point to dim everything else, and set whether it shows only what is directly connected or everything below it.
- **One network at a time.** Choose LAN, IoT or any other network in the Networks pane, or All. The lists keep only its devices, the map dims the rest, and it combines with the filter field and with a chosen switch or access point.
- **Filters that dim instead of hiding.** Matches are marked in cyan, and they and their path to the gateway stay bright. Save the filters you use often.
- **Bandwidth** per device, always from the device's own side: ↓ is what it downloads. A switch port's rate is used only when a client has no rate of its own and is alone on the port, and it is marked `port`.
- **An event log** of devices going down, coming back, joining, leaving, appearing for the first time or changing address. It keeps the last 5,000.
- **Five panes** (Networks, Infrastructure, Clients, Info, Event Log), each of which can be hidden from the bar at the top of the window. The bar also has zoom, Tidy, Hide Offline and the style.
- **Your colours and fonts**, through a [DevStyle](https://github.com/jsglazer/devstyle) profile.

## Setting it up

1. In UniFi Network, create an API key under Settings ▸ Integrations.
2. In net-monitor, open Settings, enter the gateway's address and the key, and choose Save and Connect.
3. Allow local network access when macOS asks.
4. Check the certificate fingerprint in the main window and approve it. The key isn't sent until you do.

To look around first, choose Open Sample Network. It is an invented network and needs no gateway.

Bandwidth, links, network names and remembered offline clients come from an undocumented UniFi API that can change between versions. If it does, the map keeps its last known links and shows bandwidth as unavailable, and status keeps working. Tested with UniFi Network 11.1.61.

## Filters

| Type | To find |
|---|---|
| `on SW02` | clients attached to a switch or access point; separate several with commas |
| `path macbook.local` | everything between the gateway and one device, by name, hostname, IP or MAC |
| `uptime < 0:05:00` | what restarted or connected recently; also `>`, `<=`, `>=`, and times like `90s`, `5m`, `2h` or `3d` |
| anything else | names, IPs and MACs that contain it |

For a client, the time is how long it has been connected. For switches, access points and the gateway, it is the time since they started.

## Keys

| Key | Does |
|---|---|
| `/` or ⌘F | go to the filter |
| Tab, ⇧Tab | move between the lists and the map |
| arrows | move the selection |
| `+`, `-`, `0` | zoom in, zoom out, fit the map |
| `h` | hide or show everything offline |
| Escape | clear the filter, then the selection, then the network |

On the map, scroll with a trackpad to pan and pinch to zoom. A mouse wheel, or ⌘ with scrolling, also zooms. With a mouse, pan by dragging with ⌥ or the middle button. Drag across empty space to select devices with a box, and ⇧-click or ⇧-drag to add to the selection. ⌘-click several switches to list their clients together. Hiding offline devices also hides red ones, unless something online is attached to them.

## Privacy and safety

- **Read-only.** All UniFi traffic goes through one type that refuses any request but GET, and tests hold it to that.
- **The key** is stored in your Keychain and sent only to the gateway whose certificate you approved. If the certificate changes, polling stops until you approve the new one.
- **Nothing leaves your network.** The app talks to your gateway and, while the gateway answers, pings your devices. It has no analytics and no update check.
- **Sandboxed**, with permission only for outgoing connections and the shared DevStyle folder. Its data is plain JSON inside its own container.

## Building

You need macOS 15 or later and Xcode with Swift 6.

```sh
make test      # core and service tests, no network needed
make build     # the app, unsigned
make replay    # run it with the sample network
make lint      # needs swiftformat and swiftlint
```

`NetMonitor.xcodeproj` is generated from `project.yml` by [XcodeGen](https://github.com/yonaskolb/XcodeGen). To sign the app yourself, change the team, bundle ID and App Group there and in `NetMonitor.entitlements`.

| Folder | Holds |
|---|---|
| `Sources/NetMonCore` | topology, status, filters, events, layout: pure logic with no interface or network code |
| `Sources/NetMonServices` | the UniFi client, certificate check, ping, Keychain, storage and the sample network |
| `Sources/NetMonApp` | the SwiftUI and AppKit interface |

## License

[MIT](LICENSE)
