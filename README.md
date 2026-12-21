# ZashFi

A free Android app for managing OpenWrt routers with LuCI, and AdGuard Home, from your phone.
Free software under the GNU General Public License version 3.

ZashFi connects directly to the OpenWrt router and AdGuard Home instance you configure on your
local network or VPN. Demo mode lets you try the interface with sample data.

## Timed internet access

Select a LAN device in **Devices** or **Parental Controls** and choose **Allow internet for…**.
Enter hours and minutes (1 minute to 7 days), then review the cutoff in your phone's local time.
The countdown starts at review and includes time offline. Use **Replace timer** to start a new
duration, **Cancel timer** to remove the cutoff, or **Resume internet** after it expires.

This requires OpenWrt firewall4, a readable router time zone and accurate clocks.
The router blocks new LAN-to-WAN connections for that MAC address at the cutoff even
when ZashFi is closed. Existing streams may continue. Family rules and schedules still apply.

## Install the Flutter preview

Download **ZashFi-Preview.apk** from the [preview release](../../releases/tag/preview)
or the **ZashFi-beta** artifact in GitHub Actions. The preview uses the Android package
`com.shaazifi.app.v2.preview`. It installs alongside the earlier Kotlin beta and has its
own saved logins. Timers already stored on your router appear when you connect.

## What it does

**See your network**
- Home: internet status, speed, devices, processor and memory at a glance
- Home shows CPU temperature when the router exposes [readable thermal sensors](docs/router/README.md#cpu-temperature)
- Devices: names, addresses, makers; fixed addresses, names, blocking; wake-on-LAN
- Interfaces and ports, live traffic, system health, kernel and system logs, services
- Wi-Fi: networks, guest network with a QR code, mesh (with UnTangled), WireGuard peers
- Diagnostics run on the router: ping, trace route, DNS lookup
- Speed test with a live gauge: ping, jitter, download and upload, measured on the phone
- Best Wi-Fi channel: the router scans its neighbours and suggests the quietest channel per band,
  with a one-tap switch that uses the router's automatic undo

**Change settings safely**
- Wi-Fi name, password, channel, width, country and power; join another Wi-Fi network
- Port forwarding, DMZ, parental rules, firewall zones and traffic rules, static routes
- Internet (WAN), IPv6, DDNS, UPnP, Smart Queue, VPN tunnels, time zone, router name
- Every change is shown to you first and uses the router's automatic undo: if the app loses
  contact after a change, the router puts the old settings back by itself
- One-off actions (restart a service, restart the router, change the router password) ask first,
  and the risky ones need a word typed

**AdGuard Home**
- Dashboard, protection on/off and temporary pause
- Live DNS queries, retained history, per-device filtering and query details
- Export all retained queries, a device's queries, or the current filters as CSV or plain text
- Blocklists, custom rules, blocked services, clients, access lists, DNS rewrites, DNS
  settings, log and statistics settings, safe search

**Made for a phone**
- Fingerprint sign-in (password kept encrypted in the phone's secure hardware) and app lock
- Quick Settings tiles, home-screen widget, alerts for new devices and internet outages
- Home address plus VPN address (for example Tailscale) per router
- Activity log of changes; devices from all your routers in one searchable list
- Light, dark or system theme; demo mode without a router

## Router setup

Any OpenWrt router with LuCI should work. The app uses rpcd (the router's RPC service) through
LuCI's web server:

```sh
# OpenWrt with opkg
opkg update && opkg install rpcd-mod-luci rpcd-mod-iwinfo
# OpenWrt with apk
apk update && apk add rpcd-mod-luci rpcd-mod-iwinfo
/etc/init.d/rpcd restart
```

Live traffic uses `luci-bwc`, which comes with LuCI's status module (`luci-mod-status`). Other
packages (AdGuard Home, DDNS, Smart Queue, WireGuard, Tailscale) are optional; screens that need
a missing package say so.

**Logins other than root:** install the app's permission file `docs/router/shaazifi.json`
(instructions in `docs/router/README.md`). Features the login cannot use are hidden.

UnTangled (https://github.com/bidhata/untangled) is optional: when installed, its pages are used
as the fallback for settings the app does not change itself; otherwise LuCI's pages are.

## Troubleshooting

- **Cannot connect:** open the same address in a browser on the phone; check http/https and the
  port. The app only connects to private addresses (home network, Tailscale range).
- **Certificate changed:** the app refuses to connect until you approve the new certificate.
  Approve it only if you know why it changed (for example a router reset).
- **Sign-in or screens time out while LuCI works in a browser:** some LuCI versions stall on
  parallel requests (openwrt/luci issue 9091). Limiting the web server to one request at a time
  helps (tip from LuCI Mobile's README):
  ```sh
  uci set uhttpd.main.max_requests=1 && uci commit uhttpd && /etc/init.d/uhttpd restart
  ```
- **A screen says "The router does not allow this":** see "Logins other than root" above.

**Router tools**
- App store for router software: featured add-ons for home networks (AdGuard Home, Smart Queue,
  usage tracking, Tailscale, WireGuard and more), search across every OpenWrt package, one-tap
  install, remove and update. Packages the router needs to start are never offered for removal.
  Uses LuCI's software helper (`luci-app-package-manager`, or `luci-app-opkg` on older OpenWrt)
- Backup and restore: save all router settings to the phone, keep the last 10, share one, or
  restore from a saved backup or a file. The router checks the archive first, the app saves a
  copy of the current settings, and restoring needs RESTORE typed

## Releases

GitHub Actions checks every push (analyze, tests, a debug APK under the run's Artifacts) and
publishes signed releases on the Releases page when you push a `v*` tag or run the Release
workflow. One-time setup and steps: [docs/releasing.md](docs/releasing.md).

## Build

ZashFi uses Flutter and Dart. The CI build uses Flutter 3.50.1, Android SDK platform 37
and JDK 21.

```sh
flutter pub get
flutter analyze
flutter test
flutter run                 # on a connected phone or emulator
flutter build apk --release
```

The code is laid out like the Kotlin app it replaces: `lib/core` (connection core: address
guard, certificate pinning, ubus and AdGuard clients, sessions and secrets), `lib/feature`
(one folder per feature, with its screens under `ui/`) and `lib/ui` (theme and shared widgets).
The few Android-only pieces (the gateway address, Quick Settings tiles,
the home-screen widget) live in `android/app/src/main/kotlin` and talk to Dart over the
`com.shaazifi.app/native` channel.

## Privacy

ZashFi sends sign-in credentials to the router or AdGuard Home you configure. The speed test is
the one exception to "only your own devices": when you press Start it downloads and uploads test
data with Cloudflare's public speed test (speed.cloudflare.com), and sends nothing else. Saved passwords
are encrypted on the phone. DNS exports open Android's share menu so you can choose where to
send the file. See the [privacy policy draft](docs/play/privacy-policy.md).

## Credits

- [UnTangled](https://github.com/bidhata/untangled) by Krish Paul and contributors helped shape
  the original router-management experience.
- [LuCI Mobile](https://github.com/cogwheel0/luci-mobile) by cogwheel0 and contributors informed
  the OpenWrt feature coverage and troubleshooting.
- [OpenWrtManager](https://github.com/hagaygo/OpenWrtManager) by hagaygo is credited as an early
  inspiration for LuCI Mobile.
- [AdGuard Home Manager](https://github.com/JGeek00/adguard-home-manager) by JGeek00 informed
  the AdGuard control and query-log feature set.
- The OpenWrt and LuCI contributors and the AdGuard Home team maintain the router interfaces
  and DNS service that ZashFi connects to.

See [CREDITS.md](CREDITS.md) for the full acknowledgments and licences.

## Licence

ZashFi is an independent project licensed under the [GNU General Public License version 3](LICENSE).
