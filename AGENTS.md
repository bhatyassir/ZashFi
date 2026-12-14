# AGENTS.md — Working Rules for AI Agents on ZashFi

Read this file and `CONTEXT.md` before making changes in the project root.

## 1. Build & Test Environment

- **Use JDK 21 and the Android SDK installed locally** before running Gradle. On Windows:
  ```powershell
  $env:JAVA_HOME = (Get-ChildItem "C:\Program Files\Eclipse Adoptium\jdk-21*" | Select-Object -First 1 -ExpandProperty FullName)
  $env:ANDROID_HOME = "$env:LOCALAPPDATA\Android\Sdk"
  $env:PATH = "$env:JAVA_HOME\bin;$env:PATH"
  ```
  (`app/build.gradle.kts` sets `jvmToolchain(21)`.)
- **Run Gradle verification in one command:** `.\gradlew.bat testDebugUnitTest assembleDebug assembleBeta --console=plain`. Never report tests as passing unless `testDebugUnitTest` exited 0 with 0 failures after your final edit.
- **Avoid running multiple concurrent Gradle commands on Windows** — `gradle.properties` uses `-Xmx3072m` + parallel workers; concurrent invocations contend on `.gradle` locks and `DataStore` temp files.

## 2. Critical Technical Pitfalls (Observed in This Repo)

1. **Kotlin 2.4.21 + AGP 8.13.2 D8 non-local return bug:**
   Never use `return@key` (or non-local returns) inside `@Composable` inline `key(...) { ... }` blocks (e.g., in `FeatureScreens.kt`). D8 fails with `$$$$$NON_LOCAL_RETURN$$$$$`. Use early `if (...) { ... } else { ... }` instead.
2. **OkHttp Redirect SSRF Protection (`HttpFactory.kt` + `AddressGuard.kt`):**
   `AddressGuardInterceptor` MUST stay wired via `.addNetworkInterceptor(...)` (or an equivalent post-redirect hook), NOT `.addInterceptor(...)` alone. OkHttp's `RetryAndFollowUpInterceptor` resolves redirect targets between app and network interceptors; moving `AddressGuardInterceptor` to `.addInterceptor(...)` lets HTTP redirects to public IPs slip through. The current equivalent hook is: `HttpFactory` sets `followRedirects(false)`/`followSslRedirects(false)` and the single app `AddressGuardInterceptor` loops over `Location` headers, validating each target before its own second `chain.proceed(...)`. Do not re-enable OkHttp automatic redirects without restoring the network interceptor.
3. **Windows `DataStore` Unit Tests (`AlertRulesTest`, `LocalNetworkAccessTest`):**
   AndroidX `DataStore` fails on Windows (`IOException: Unable to rename ...preferences_pb.tmp`) when multiple instances target the same file or a previous instance wasn't closed/scoped uniquely per test. Use an injected in-memory/test `DataStore` rather than sharing a singleton path across tests (see `com.shaazifi.app.test.InMemoryPreferencesDataStore`).
4. **JUnit 4 `@Test` + `runTest`:**
   `= runTest { ... }` can infer a non-`Unit` return type and trigger JUnit4 `InvalidTestClassError: Method ... should be void`. Always declare `: Unit = runTest { ... }` or use block bodies `{ runTest { ... } }`.
5. **OpenWrt 25.x Compatibility (`apk` vs `opkg`):**
   Some OpenWrt 25.x builds use `/usr/bin/apk` rather than `opkg`. Keep package queries compatible with both (`RouterReader.kt`).
6. **`rpcd` ACL Sync (`docs/router/shaazifi.json`):**
   Every new `ubus` call added in `RouterReader.kt` or `RouterChanges.kt` (for example thermal sysfs reads or cron writes) MUST have matching read/write permissions in `docs/router/shaazifi.json`. `RouterAclSyncTest` checks this automatically. Note that `rpcd` resolves symlinks before applying the ACL, so resolved `/sys/devices/*` patterns are needed in addition to `/sys/class/*`.

## 3. Live Router & Network Safety Rules

- **Do not run ADB or live network tests against a real router's mutating endpoints unless the owner explicitly asks for that exact change.**
- **No hardcoded credentials or secrets** in code, tests, or committed config.
- **Keep `AddressGuard` strict:** never weaken private/LAN-only IP guards (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`, `100.64.0.0/10` Tailscale CGNAT, ULA/link-local IPv6). Remote access must go through a private VPN address; public IPs and hostnames are refused by design.
- **Never echo router credentials in answers or logs.** `ubus call network.wireless status` and `uci show wireless` return plaintext Wi‑Fi keys; strip them from any output shown to the user.

## 4. Git / PR Handoff (2026-12-07)

- Work branch: `zashfi-enhancements`; upstream is `origin` (`bhatyassir/ZashFi`, read-only); personal fork is remote `fork` (`rohan-js/ZashFi`).
- Draft PR #1 is open: `bhatyassir/ZashFi:zashfi` ← `rohan-js:zashfi-enhancements`. It was opened as a **draft**, with no reviewers/labels, by the owner's explicit choice. Do not mark it ready or add reviewers without asking.
- `CONTEXT.md` and `AGENTS.md` are part of the PR and are **sanitized**. When editing them locally, commit and push to `fork/zashfi-enhancements` to keep the PR in sync; do not reintroduce real IPs, SSIDs, device names, Tailscale hostnames, local Windows paths or the companion-repo location.
- Keep `docs/router/shaazifi.json` and `RouterAclSyncTest` in step for every new ubus call.
- Last verified state: **547 tests, 0 failures**; `assembleDebug` and `assembleBeta` succeed. Re-run the full Gradle command after any final edit before claiming green.

## 5. AdGuard Per-Device Blocking — Design Constraints

AdGuard rules operate at the **DNS hostname** level: `||example.org^$client=<value>` blocks a domain and its subdomains for one client. The `client` modifier accepts an IP address, CIDR, or the **name of a persistent client**; **ClientIDs are not supported** in this modifier (quote names with spaces). It cannot block a URL path or HTTPS content, and devices using DoH/DoT (Android Private DNS) or a separate VPN DNS bypass it. Required endpoints (`/filtering/status`, `/filtering/set_rules`, `/clients/add`, `/clients/delete`) are already allow-listed in `AdGuardApi.kt`. Do not promise "perfect URL blocking" — describe it as per-device domain control. See `CONTEXT.md` §10 for the pending design.

## 6. Diagnosing Live Wi‑Fi / Router Issues

Do **read-only** checks first (`uptime`, `free`, `/proc/net/dev`, `iwinfo <dev> info`, `iwinfo <dev> assoclist`, `ip neigh`, `ping`, conntrack count, `dmesg`). Distinguish router health (load, WAN, other clients) from a weak client radio link (low SNR, asymmetric rates, jitter, ARP INCOMPLETE). Do not change wireless settings, reboot, or run mutating ubus calls unless the owner explicitly authorises that exact change. If a change is proposed, state that it briefly disconnects all Wi‑Fi clients and give the exact revert command.
