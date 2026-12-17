# CONTEXT.md — ZashFi

Last updated: 2026-12-07

## 1. What This Project Is

**ZashFi** (`com.shaazifi.app`, upstream clone of `https://github.com/bhatyassir/ZashFi`) is a native Android (Kotlin + Jetpack Compose) management app for **OpenWrt** routers (via `ubus` JSON-RPC) and **AdGuard Home** (via its HTTP REST API), with integrated router thermal monitoring.

The app is designed for LAN-only use. Connections are restricted to RFC1918 ranges, Tailscale's `100.64.0.0/10`, loopback and local IPv6; public IPs and public hostnames are refused by `AddressGuard`. Remote access is expected to happen through a private VPN address, never through port forwarding or a public domain.

## 2. Toolchain & Build Environment

- **JDK:** Temurin JDK 21 (`app/build.gradle.kts` sets `jvmToolchain(21)`).
- **Android SDK:** platform 36, build-tools 36.0.0 and 35.0.0.
- **Gradle / Kotlin / AGP:** AGP 8.13.2, Kotlin 2.4.21, `compileSdk = 36`, `minSdk = 26`, `targetSdk = 36`.
- **Verification command (PowerShell):**
  ```powershell
  $env:JAVA_HOME = (Get-ChildItem "C:\Program Files\Eclipse Adoptium\jdk-21*" | Select-Object -First 1 -ExpandProperty FullName)
  $env:ANDROID_HOME = "$env:LOCALAPPDATA\Android\Sdk"
  $env:PATH = "$env:JAVA_HOME\bin;$env:PATH"
  .\gradlew.bat testDebugUnitTest assembleDebug assembleBeta --console=plain
  ```
- **Helper script:** `tools/build_check.bat`.

## 3. Architecture & Code Map

- `AppContainer.kt` — manual dependency injection for `TrustStore`, `WifiBinder`, `HttpFactory`, `UbusClient`, `AdGuardClient`, `RouterReader`, repositories and state holders.
- `core/net/` — `TrustStore.kt` (DataStore-persisted certificate pinning), `WifiBinder.kt` (Wi-Fi socket binding + IPv6 ULA/link-local), `HttpFactory.kt`, `AddressGuard.kt` (SSRF/LAN-only validation).
- `core/ubus/` — `UbusClient.kt`, `UbusError.kt` (JSON-RPC, cancellable calls, session refresh, subpath preservation).
- `core/adguard/` — `AdGuardApi.kt`, `AdGuardClient.kt`, `AdGuardError.kt` (allow-listed REST calls, UTF-8, legacy fallbacks).
- `core/session/`, `feature/routers/`, `feature/settings/` — app lock, biometric gate, Keystore secrets, session manager, profiles, sign-in, reconnect.
- `feature/home/` — home dashboard, parsers, repository/state holder, bandwidth meter and picture view, local history stores.
- `feature/router/` — `RouterReader`, feature specs/mappers/screens, safe change runner, diagnostics, thermal and status panels, cron/Wi-Fi extras.
- `feature/devices/`, `feature/alerts/`, `feature/guestqr/`, `feature/quick/`, `feature/widget/` — devices and quotas, alerts, guest QR and expiry, quick tiles, widget.
- `feature/adguard/` — dashboard, query log with filters/export/inspector, nine management pages including bulk DNS rewrites.
- `feature/web/` — authenticated shell, navigation, secure WebView for full LuCI/UnTangled access.
- `docs/router/shaazifi.json` and `docs/router/README.md` — rpcd ACL definitions and router setup guide.

## 4. Router Thermal Monitoring

Thermal sensors are read from `/sys/class/hwmon/hwmon*/temp*_input|label|max|crit` and `/sys/class/thermal/thermal_zone*/type|temp` through ubus `file read/list`. Because rpcd resolves symlinks before applying the ACL, the ACL contains both `/sys/class/*` and resolved `/sys/devices/*` patterns. Displayed on Home and System health, fed to the high-temperature alert, and recorded locally for 30-minute trend detection.

## 5. Improvement Workstreams

All eight planned workstreams (WS1–WS8) were implemented locally: build/manifest/ProGuard, core net/RPC, auth/session/settings, thermals and home, router mutations, devices/alerts/widget, AdGuard UI/export, and UI/WebView/tests. See the commit history for details.

## 6. Test Status

`.\gradlew.bat testDebugUnitTest assembleDebug assembleBeta --console=plain` → **BUILD SUCCESSFUL**, **547 tests, 0 failures, 0 errors, 0 skipped**.

Ten previously failing tests were fixed: JUnit void-return signatures, redirect SSRF validation, cancellable ubus calls, CSV control-character sanitization, deterministic live-log polling, Windows DataStore test isolation, navigation history expectations, and non-LAN access-rule parsing.

## 7. LuCI Parity Work

- Corrected all deep links so they point at LuCI pages present on a stock OpenWrt install; removed links to optional LuCI apps that may not exist.
- Every feature screen offers an "Open in LuCI" fallback. Change forms are gated by `Capabilities.canChangeFeature()`.
- Added read-only panels: Processes, live routing table, nftables rules, channel analysis, per-radio Wi-Fi clients, port traffic, interfaces, NAT rules, IP sets, custom-rules notice, Tailscale peers, cron jobs, dnsmasq DNS settings, nlbwmon config, AdGuard package config.
- Added a phone-local settings snapshot export (restore deliberately stays in LuCI because it can change the LAN address), guest Wi-Fi creation, and narrowly scoped UCI writes for WPS/WDS, isolation, MAC filtering and guest VLAN.
- `RouterAclSyncTest` keeps `docs/router/shaazifi.json` in step with every read/write the app performs.

## 8. Companion Features

1. **Guest QR with expiry** — whitelisted durations, confirmable one-tap disable plan.
2. **Quick tile actions** — Pause AdGuard and Night LEDs request real confirmed changes.
3. **DNS rewrite bulk editor** — import/export with a preview and confirmation.
4. **AdGuard package config** — read-only panel for `uci adguardhome`.
5. **MAC filtering and WPS/WDS** — read-only panel plus narrowly validated change plans.
6. **Client isolation / guest VLAN** — validated plans and forms.
7. **Per-device quotas** — phone-local daily limits with 80% warning / 100% over.
8. **Internet downtime timeline** — up/down events with outage summary and 7-day uptime.
9. **Cron/LED schedule editor** — strict two-line LED schedule that preserves other jobs.
10. **Thermal history and trends** — per-sensor samples, °C/hour trend, dangerous-rise detection.
11. **MAC filtering device picker** — multi-select devices from the router's known-device list, with manual entry still available.

Firmware flashing, package installation, free-form UCI editing, custom firewall rule text, SSH keys, VPN private keys, theme/language and raw ubus remain LuCI-only, reachable through the app's secure WebView.

## 9. Git / Pull Request State (handoff, 2026-12-07)

- Local branch: `zashfi-enhancements`, created from the upstream snapshot. Original branch `zashfi` is untouched.
- Remotes: `origin` = upstream `bhatyassir/ZashFi` (read-only for the owner's account); `fork` = `rohan-js/ZashFi`.
- **Draft PR #1:** `https://github.com/bhatyassir/ZashFi/pull/1`
  - Base `zashfi` ← head `rohan-js:zashfi-enhancements`
  - **Draft**, no reviewers, labels or milestone assigned (by owner's choice).
  - 199 files, ~14.8k insertions / ~3k deletions.
- Four logical commits on the branch:
  1. `build:` build hardening + core network/RPC unit-test fixes
  2. `feat:` LuCI parity, safe router changes and ACL coverage
  3. `feat:` companion features (guests, devices, AdGuard, local history)
  4. `docs:` sanitized contributor and architecture notes
- The PR was opened with these docs already sanitized. If these handoff notes are edited locally, commit and push to `fork/zashfi-enhancements` to keep the PR in sync.
- Final verification after the upstream merge: `.\gradlew.bat testDebugUnitTest assembleDebug assembleBeta --console=plain` → **BUILD SUCCESSFUL, 552 tests, 0 failures, 0 errors**.
- PR body is detailed English; deliberately contains no real network addresses or local environment actions.
- **2026-12-17:** upstream `zashfi` advanced with commit `64f13e1` ("ZashFi V2 Beta 2 CPU temperature"), which initially made PR #1 conflicting. Merged upstream into the PR branch (commit `f38939d`), keeping upstream's `-beta.2` debug-signed beta and CPU-temperature StateFlow while retaining the local hwmon/thermal sensor coverage, a single shared `readThermalFile`, and both CPU-temp and hottest-sensor tiles on Home. All conflicts resolved; build and 552 tests green; branch pushed to the fork. PR mergeability was still being recalculated by GitHub at last check.

## 10. Pending Request: Per-Device Website Controls (not implemented — owner said "not now" on 2026-12-06)

Goal: from ZashFi, choose a device and block/allow specific websites for that device only.

**Feasibility (verified against AdGuard Home's rule syntax documentation):**
- AdGuard filtering works at the **DNS hostname** level. `||example.org^$client=<value>` blocks that domain and its subdomains for a single client.
- The `client` modifier accepts an IP address, a CIDR range, or the **name of a persistent client** added in AdGuard's Client settings. **ClientIDs are not supported** in this modifier — use the client's display name (quote names containing spaces).
- Therefore: domain-level, per-device blocking is possible; **full URL/path blocking is not** (DNS never sees the path, and HTTPS content is encrypted). Do not describe this as "perfect URL blocking".
- Bypasses: Android Private DNS (DoT), browser DoH, or a VPN supplying its own DNS. Device identification is most reliable with a fixed DHCP address or a named persistent AdGuard client.

**No new endpoint permissions are needed.** `AdGuardApi` already allow-lists:
- `GET /filtering/status` (read current `user_rules`)
- `POST /filtering/set_rules` (replace the rule list)
- `POST /clients/add` / `POST /clients/delete` (persistent clients)
- `GET /filtering/check_host` (limited: checks a host globally, not for a specific client)

**Suggested implementation:**
1. New screen under AdGuard (e.g. "Site controls"): pick one or more devices using the existing `MultiDevicePicker` in `FormPickers.kt`.
2. Enter domains (one per line), choose Block or Allow; generate `||domain^$client=<ip|name>` rules.
3. Tag ZashFi-managed rules with a stable `! zashfi:site-control` comment so only our own lines are edited; read → diff → preview → confirm → `set_rules`.
4. Group the existing rules by device for management; one-tap remove.
5. Reuse the parse/diff patterns from `AdGuardRewriteBulk.kt`.
6. Add JVM tests with a fake `AdGuardCaller` covering rule generation, escaping, diffing and rejections.
7. Time-of-day scheduling is **not** part of AdGuard rule syntax; leave it for a later WorkManager-based change (full-internet schedules already exist under Parental controls).

## 11. Wi-Fi Performance Investigation (2026-11-29, read-only — no router changes made)

Owner reported gradual slowdown for phone and laptop located upstairs on the 2.4 GHz SSID.

Findings from read-only router checks:
- Router healthy: load average ~0.00, ~200 conntrack entries, WAN negotiated at 100 Mbps, other wired/wireless clients reply normally.
- The upstairs clients showed weak 2.4 GHz signals (roughly −71 to −74 dBm, SNR 18–21), asymmetric link rates (good downlink, poor uplink), large ping jitter, and at one point the phone stopped answering ARP/ping entirely for several minutes.
- 5 GHz radio was up but had no clients — it penetrates the floor worse.
- Neighbour scan found only one weak AP; interference was not the main cause.
- Conclusion: weak floor-penetrating 2.4 GHz link / client association problem, not router overload.

Suggested but **not applied** (owner had not authorised a change): set `wireless.radio0.htmode` from `HE40` to `HE20` and reload Wi‑Fi; this often improves stability for weak links at the cost of peak link rate. Do not lower TX power while coverage is already marginal. Long-term fix is an upstairs AP/mesh node with Ethernet backhaul. If the owner later asks for this, ask for explicit approval first.

## 12. Open Backlog (brainstorm, not committed)

Priorities discussed but not implemented: dedicated least-privilege rpcd user; 24/7 telemetry recorder and trend alerts; persisted guest passes with a real WorkManager timer; wire quota alerts into `AlertWork`; CI workflow plus signed beta; general cron editor; config drift detection; per-device site controls (§10). Keep all changes inside the existing safety model: strict `AddressGuard`, ACL sync for every new ubus call, allow-listed changes with automatic rollback, no secrets in code or config.
