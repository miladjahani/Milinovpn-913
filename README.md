<p align="center">
  <a href="https://github.com/miladjahani/Milinovpn/stargazers"><img src="https://img.shields.io/badge/%E2%98%85_STAR-84cc16?style=for-the-badge&labelColor=0b140b&logo=github&logoColor=white" alt="Star this repository" /></a>
  <a href="https://github.com/miladjahani/Milinovpn/fork"><img src="https://img.shields.io/badge/FORK-84cc16?style=for-the-badge&labelColor=0b140b&logo=github&logoColor=white" alt="Fork" /></a>
  <a href="https://github.com/miladjahani/Milinovpn/issues"><img src="https://img.shields.io/badge/ISSUES-84cc16?style=for-the-badge&labelColor=0b140b" alt="Issues" /></a>
  <a href="https://github.com/miladjahani/Milinovpn/releases"><img src="https://img.shields.io/badge/RELEASES-84cc16?style=for-the-badge&labelColor=0b140b&logo=rocket&logoColor=white" alt="Releases" /></a>
</p>

# MiliConfig VPN (Android · Windows · Linux — Flutter + Go)

**One vibrant app. Multiple ways to stay connected — powered by MiliConfig & Xray-core.**

MiliConfig VPN brings customizable Cloudflare Workers & Pages deployment, **VLESS**, **WARP**, **MASQUE**, **Serverless**, **Psiphon**, **Tor**, a **REAL** Cloudflare/WARP/MASQUE scanner, and **Mili Hub** (a bundled Clean IP pool with country filters, 1-tap Fragment & WARP OBF presets, and live Mili Panel sync) together in a modern Material You Expressive Android client.

## Key Capabilities

- **One-Tap Cloudflare Deployment:** Guided Setup Wizard deploys private Workers & Pages directly from the app using your own Cloudflare account (with Domain Fronting, ECH, and Tor fallback).
- **Multi-Protocol Core:** Native Go Xray-core (`xray/`), Psiphon (`psiphon/`), Tor + lyrebird, WARP, MASQUE and Serverless, each with live status and node selection.
- **Mihomo with routes:** the alternate Clash/Mihomo engine gives each purpose its own node — AI, streaming, development, social and the rest — picks it by hand or by speed, reads live node delays from the running core on Android and Windows, and shows each subscription's used traffic, plan and expiry days.
- **Bento Dashboard & Settings:** three focused tabs (Dashboard, Scanner, Settings), a modular 1x1/2x1/2x2 dashboard with drag-and-resize editing, expandable tools for speed, core, IP/DNS and configurable quick settings, plus a unified expressive settings centre.
- **Built-in REAL Scanner (`scanner/`):** Scan live Cloudflare IPs and WARP/MASQUE endpoints tuned to your ISP.
- **Mili Hub Built-In:**
  - **Bundled Clean IP Pool:** Browse by country, lock a **Fixed IP**, or apply a random batch to VLESS Clean IPs in 1 tap.
  - **Mili Presets:** 1-tap TCP Fragment presets (`Mili Balanced`, `Mili Aggressive DPI Bypass`, `Mili Stealth`, `Mili High-Speed`), WARP OBF profiles (`OBF LITE`, `OBF BALANCED`, `OBF AGGRESSIVE`, `OBF STEALTH`), and DNS/Anti-Sanction presets.
  - **Mili Panel Sync:** Pull live `/ips` from any deployed MiliConfig Panel or import user subscriptions directly into Chain Proxies.
- **Dynamic Material You UI (7 palettes):** Sage Mint, Bettbox Blue, Deep Teal, Soft Lavender, Warm Amber, Soft Coral and Graphite Slate. Connected states, charts, halos and controls all follow the selected palette instead of a fixed green.
- **Everyday Power Tools:** Per-app proxy, Chain Proxies (VLESS/VMess/Trojan/Shadowsocks/WireGuard/Hysteria), Routing rules, DNS/FakeDNS, LAN sharing, Live Logs, and Config import/export.

## Windows & Linux builds

Every release also carries desktop builds of the same client:

| Platform | Asset |
| --- | --- |
| Windows x64 | `miliconfig-<version>-windows-x64-setup.exe` — the installer (Start Menu entry and uninstaller included) |
| Linux x64 | `miliconfig-<version>-linux-x64.tar.gz` — unpack and run `./miliconfig` |

The desktop builds carry their own tunnel: Connect starts the bundled Xray-core (the installer
puts `xray.exe`, `wintun.dll` and the geo files next to the app) with the same config the
Android build makes. In VPN mode — the default — the core creates its own TUN interface,
moves the default routes into it, keeps its own server connection out of it and, on Windows,
blocks DNS and IP-version leaks with WFP filters. **The whole system is tunneled**: games,
terminals, update services and apps that ignore proxies go through the node too. On Linux the
same needs root (`sudo ./miliconfig`); without administrator/root rights the core falls back to
the system proxy at `127.0.0.1:10808` and says so, so Connect never fails just because the
interface could not be created. The core stops, and the routes, resolver and proxy are put
back, on disconnect and when the window closes.

Windows: a whole-system tunnel needs administrator rights, so at launch the app restarts
itself with them (one UAC prompt) when the account belongs to Administrators. That cannot be
declared in the executable's manifest — the linker writes its own and merging a second one
fails the build — so the app asks Windows itself. A standard account is not prompted at every
start: it runs as it is and gets the proxy fallback with a message. The build is not
code-signed yet, so SmartScreen may warn before it starts.

Desktop extras: a navigation rail with `Ctrl+1…3` on wide windows, a `Ctrl+K` command palette,
a remembered window size and position, native file dialogs, and updates that download their
platform file (the Windows installer, the Linux archive) into Downloads.

Build them locally (Linux needs GTK 3 and the X11 headers):

```bash
sudo apt-get install ninja-build libgtk-3-dev libx11-dev libxi-dev libsecret-1-dev libjsoncpp-dev
bash scripts/fetch_tor_bridges.sh
(cd worker && npm install --no-package-lock && npm run minify)
flutter pub get

flutter build linux --release     # build/linux/x64/release/bundle
flutter build windows --release   # on Windows: build/windows/x64/runner/Release
```

The release workflow builds both on GitHub runners (`ubuntu-latest`, `windows-latest`) after
the Android job creates the release, and attaches the installer and the archive to it. The
Windows installer is built from `windows/installer.iss` with Inno Setup, which the runner
already has.

## Building & Releasing APKs (GitHub Actions)

Every release APK must be signed with the **same** keystore. Android only installs an update when the package name and signing certificate match; otherwise it asks the user to uninstall the installed app first. The release workflow restores one persistent keystore from repository secrets. When any of the four secrets is missing the run still publishes, but signs the APKs with the **debug key** and writes that fact into `SIGNING_CERT.txt` and the workflow log. A debug-signed build cannot update an app installed from a release signed with the persistent key: that user must uninstall once.

### Required repository secrets

| Secret | Value |
| --- | --- |
| `KEYSTORE_BASE64` | Base64 of the PKCS12 keystore (`base64 -w0 release.p12`) |
| `KEYSTORE_PASSWORD` | Keystore password |
| `KEY_ALIAS` | Key alias inside the keystore (for example `miliconfig`) |
| `KEY_PASSWORD` | Key password (for PKCS12 usually the same as the store password) |

Set them under **Settings → Secrets and variables → Actions**. Keep the `.p12` and both passwords in two offline backups. Never create a new key for an existing app: that would force every user to uninstall and lose the update path.

### First-time setup (new app only)

`bash scripts/make_signing_keystore.sh` does the two steps below: it creates `release.p12`, writes `release.p12.b64`, and prints the four secret values to paste into GitHub. The manual commands are:

```bash
keytool -genkeypair -v -keystore release.p12 -storetype PKCS12 \
  -alias miliconfig -keyalg RSA -keysize 4096 -validity 10000
base64 -w0 release.p12 > release.p12.b64
```

Paste the contents of `release.p12.b64` into `KEYSTORE_BASE64`. Never commit `release.p12`, `release.p12.b64`, `android/key.properties`, or `android/keystore/release.p12` (all are git-ignored).

### Release checklist

1. Bump `version` in `pubspec.yaml` (`2.4.9+24`: the number after `+` is the Android `versionCode` and must always increase).
2. Update `RELEASE_NOTES.md`.
3. Commit and push `main`.
4. Tag the matching version and push the tag, or run the Release workflow manually from `main` (both use the version in `pubspec.yaml`):
   ```bash
   git tag v2.4.9 && git push origin v2.4.9
   ```
5. GitHub Actions (`.github/workflows/release.yml`) installs Flutter's pinned Android NDK, builds `xray.aar`, `libpsiphon.so`, fetches Tor and Iran geo rules, minifies `worker/worker.js`, runs `flutter test`, and signs split + universal APKs.
6. The workflow uploads `SIGNING_CERT.txt` next to the APKs. Record its `SHA-256` fingerprint and compare it on every later release; it must never change.
7. The APKs, the Linux archive and the Windows installer are also attached to the workflow run as downloadable artifacts before the release is published.

### Installing updates

A build installed before v2.1.0 can still require one uninstall when moving to v2.1.0 or newer, because those older builds used a different or debug key. From v2.1.0 onward every release uses the keystore above, so newer APKs install directly over the installed app and keep its data. Do not change the four secrets after users have installed a release.

## License

Licensed under [GNU GPL v3.0](LICENSE).
