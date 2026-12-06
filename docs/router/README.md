# Router permission file (ShaaziFi)

`shaazifi.json` tells the router's RPC daemon (rpcd) what the app may read and change.
It is in the same format as UnTangled's own file
(`openwrt/files/usr/share/rpcd/acl.d/untangled.json` in the UnTangled repository).

## Do I need it?

Usually **no**. While UnTangled is installed on the router, its own permission file already
covers everything the app uses. Install this file only if:

- you remove UnTangled from the router, or
- a screen in the app says **"The router does not allow this"**.
- **Diagnostics** says "Not permitted" or **Services** says "The router does not allow this".
  Whether UnTangled's own file covers these is UNVERIFIED; LuCI's own files do for LuCI's logins.

## What it allows

- **Read:** router status, Wi-Fi status, device lists, the system log, and the settings for
  network, DHCP, firewall, DDNS, Dual WAN, UPnP, Smart Queue, VPN, USB sharing and protection
  packages. It also allows six commands that only print information: vnstat, nlbw, tailscale
  status (two possible paths), and the package list (apk or opkg).
- **Diagnostics and services (M10b, read only):** the list of services (`rc list`; starting or
  stopping them is not allowed), and ping, trace route and DNS lookup with exactly the options
  LuCI's own Diagnostics page uses (`luci-mod-network` ACL and `diagnostics.js`). Only the host
  name at the end changes; the app accepts only plain host names and IPv4 addresses there.
  The router matches these lines with a `*` at the end, so the app's own check is the narrow one.
- **Wi-Fi radios and interfaces (phase 2 and 3, read only):** Wi-Fi scan and the channel,
  power and country lists (`iwinfo scan/freqlist/txpowerlist/countrylist`, as LuCI's Wi-Fi page),
  interfaces and ports (`luci-rpc getNetworkDevices`), live traffic (`luci getRealtimeStats`),
  WireGuard peers (`luci.wireguard getWgInstances`) and the kernel log (`/bin/dmesg -r`).
- **Devices and live traffic (read only):** the whole connection table through
  `/bin/cat /proc/net/nf_conntrack` (a plain file read of it stops at 4 KB, about a dozen
  connections), the neighbour table (`ip neigh show`: which device holds each IPv4 and IPv6
  address, and which answered recently) and the bridge table (`bridge fdb show`: which cable port
  each device is on, so devices behind a second router or access point can be told apart).
  `bridge` comes with the `ip-bridge` package; without it the app says "Cable or another router".
- **Change (named settings only, always with the router's automatic undo):** device fixed
  addresses and names; firewall block, parental, port-forward and DMZ rules; guest Wi-Fi on/off
  and the main Wi-Fi name and password; UPnP, DDNS, Smart Queue, media sharing, adblock, banIP
  and OpenVPN on/off; Smart Queue limits; the address pool; the router name; internet (WAN)
  type and settings; IPv6 from the provider on/off; WireGuard tunnels on/off. The app itself
  refuses everything else before sending (see `RouterWriter.RULES` and the section rules for
  the network config: the LAN is never changed).
- **Commands:** firewall reload, miniupnpd restart/stop/enable, ddns reload, sqm restart,
  minidlna restart/stop/enable, wake-on-LAN.
- **Phase 4 (owner-approved, each confirmed in the app):** start / stop / restart / enable /
  disable services (`rc init`; the app refuses to stop or disable uhttpd, rpcd, network,
  dnsmasq and firewall), restart the router (`system reboot`, type RESTART), change the root
  password (`luci setPassword`, type CHANGE), time zone, firewall zone policies, traffic rules
  and static routes (these three with the router's automatic undo).
- **Backup and restore (each confirmed in the app; restore needs RESTORE typed):** download the
  settings archive (`cgi-io backup`, as LuCI's Backup / Flash Firmware page), upload a backup to
  `/tmp/backup.tar.gz` (`cgi-io upload`), list it (`/bin/tar -tzf /tmp/backup.tar.gz`), restore it
  (`/sbin/sysupgrade --restore-backup /tmp/backup.tar.gz`) and restart (`/sbin/reboot`), or
  remove the upload (`file remove`). Same commands as `luci-mod-system-flash`.
- **App store (each install, removal or update confirmed in the app):** LuCI's package helper
  (`/usr/libexec/package-manager-call`, or `/usr/libexec/opkg-call` on older OpenWrt) through
  `cgi-io exec`, with `list-installed`, `list-available`, `update`, `install`, `remove` and
  `upgrade`. Same commands as `luci-app-package-manager`. The app only sends plain package names
  and refuses to remove packages the router needs to start or to be reached.
- **Never:** firmware, the LAN address, or anything else not listed here.

Note: rpcd ACLs work per config, not per setting. The narrower per-setting limits are
enforced by the app.

## How to install it (you run these; the app never changes the router by itself)

From the project folder on your computer, with the router at 192.168.1.1:

```
scp -O docs/router/shaazifi.json root@192.168.1.1:/usr/share/rpcd/acl.d/shaazifi.json
```

```
ssh root@192.168.1.1 "/etc/init.d/rpcd reload"
```

`-O` makes scp use the older copy method, which OpenWrt's small SSH server (dropbear)
accepts. UNVERIFIED on this router; if scp fails, try without `-O`.

## How to undo it

```
ssh root@192.168.1.1 "rm /usr/share/rpcd/acl.d/shaazifi.json && /etc/init.d/rpcd reload"
```

## Speed limits, Wi-Fi access, AdGuard for every device, temperature

`shaazifi.json` also covers these:

- **Speed limits** need no add-on. The app keeps its own firewall file,
  `/etc/nftables.d/50-zashfi-limits.nft`, which fw4 loads inside `table inet fw4` on every
  start and reload, so limits survive reboots. Each limited device gets a download and an
  upload limit, matched by its hardware address and by the IPv4 and IPv6 addresses it uses.
  The app writes the file with rpcd `file write` (only that path, and only a file the app
  itself would generate), runs `/sbin/fw4 check` (the old file goes back if it fails), then
  `/etc/init.d/firewall reload`. Limits only touch forwarded traffic, so they never cut the
  phone off from the router. Flow offloading lets traffic skip them; the app warns and can
  turn it off. Needs OpenWrt 22.03 or newer (fw4).

  **One-tap setup:** when the router's permission list lacks these entries, the Speed limit
  card offers "Set up speed limits". It asks for the router password once, connects over SSH
  (dropbear, password login) and runs exactly three commands: write this file to
  `/usr/share/rpcd/acl.d/shaazifi.json.new`, keep it only if `jsonfilter` can read it, then
  `/etc/init.d/rpcd reload`. The password is not stored. Reconnect afterwards so the new
  permissions apply to the app's session.
- **Who can join** changes `macfilter` and `maclist` on a `wireless` wifi-iface. An allow list
  always keeps the phone that makes the change, and a block list can't name it.
- **AdGuard for every device** sets `server` and `noresolv` on the `dhcp` dnsmasq section,
  runs `/etc/init.d/dnsmasq restart`, then checks `/usr/bin/nslookup openwrt.org 127.0.0.1`.
  If lookups fail the change is not kept and the router rolls it back.
- **Temperature** reads `/sys/class/thermal/thermal_zone*/{temp,type}` and
  `/sys/class/hwmon/hwmon*/{temp*_input,name}`. Home warns from 75 °C.

## CPU temperature

Home shows the highest available CPU sensor reading when the signed-in account can list
`/sys/class/thermal` and read the zone `type` and `temp` files. OpenWrt may require a
separate permission group for those files. The following command, run in the OpenWrt root
shell, adds a read-only group for the exact sensor files that exist on your router.

```sh
(
  set -eu
  acl_dir=/usr/share/rpcd/acl.d
  acl="$acl_dir/zashifi-thermal-read.json"
  tmp="$(mktemp "$acl_dir/.zashifi-thermal.XXXXXX")"
  trap 'rm -f "$tmp"' EXIT

  {
    printf '%s\n' '{"zashifi-thermal-read":{"description":"Read router thermal sensors","read":{"ubus":{"file":["list","read"]},"file":{'
    printf '%s' '"/sys/class/thermal":["list"]'
    for base in /sys/class/thermal /sys/devices/virtual/thermal; do
      for zone in "$base"/thermal_zone*; do
        number=${zone##*thermal_zone}
        case "$number" in ''|*[!0-9]*) continue ;; esac
        for field in type temp; do
          path="$zone/$field"
          if [ -r "$path" ]; then
            printf ',\n"%s":["read"]' "$path"
          fi
        done
      done
    done
    printf '\n%s\n' '}}}}'
  } > "$tmp"

  chmod 0644 "$tmp"
  ln "$tmp" "$acl"
  echo 'Thermal read access configured.'
)
```

The default OpenWrt root login includes read permission groups. Sign out of ZashFi and sign
back in to load the new grant. The command stops if the grant file already exists.

## Notes

- Which users get these permissions is set in `/etc/config/rpcd` on the router. On a
  standard OpenWrt install the `root` login gets all permission groups. UNVERIFIED on this
  router.
- Keep this file in step with `RouterReader` and `RouterWriter` in the app. Tests check
  the app's own lists, but not this file.
