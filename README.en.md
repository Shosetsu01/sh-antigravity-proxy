[Русский](README.md) · **English**

# SH Gravity Proxy

[Website](https://shosetsu01.github.io/sh-gravity-proxy/en.html) · [Author · @Shosetsu01](https://github.com/Shosetsu01) · [MIT](LICENSE) · macOS 14+ · Apple Silicon · Swift 6 · [Roadmap (Russian)](ROADMAP.md)

**Run Google Antigravity through your own server while other apps keep their usual network routes.** For example, your work VPN can handle internal sites while the editor reaches external services through your VPS. Compatibility depends on your VPN policy.

**[Download DMG 2.4.1 for Apple Silicon](https://github.com/Shosetsu01/sh-gravity-proxy/releases/download/v2.4.1/Antigravity-Proxy-2.4.1.dmg)** · [All releases](https://github.com/Shosetsu01/sh-gravity-proxy/releases)

Installation
------------

Already using Antigravity Proxy? [Upgrade the existing copy](#upgrading-to-sh-gravity-proxy) to avoid installing a second launcher.

1. Download the **DMG** using the link above.
2. Open it and drag **SH Gravity Proxy** into **Applications**.
3. Launch **SH Gravity Proxy** from **Applications**.

Already running 1.11.0 or later? Go to **Advanced → Check now**. If an update is available, end your session, disconnect the proxy and click **Update**.

> Apple has not notarized the app. If macOS blocks launch, you can [build from source](#building-from-source).

<details>
<summary>Verify the download (optional)</summary>

Before opening the DMG, save the [SHA-256 file](https://github.com/Shosetsu01/sh-gravity-proxy/releases/download/v2.4.1/Antigravity-Proxy-2.4.1.dmg.sha256) in the same folder. Open Terminal in that folder and run the following command.

```sh
shasum -a 256 -c Antigravity-Proxy-2.4.1.dmg.sha256
```

An `OK` result confirms the download matches the published checksum. If verification fails, do not open the DMG.

</details>

## Upgrading to SH Gravity Proxy

If you already use Antigravity Proxy, update it via Advanced → Check Now. Sparkle and `./build.sh --install` may retain the previous filename. Check the name and version in the window. Keep only one copy. For a manual upgrade, quit the editor and launcher, rename the old launcher to `SH Gravity Proxy.app`, then replace it with the app from the DMG. Leave the Google editor unchanged.

## Menu and settings in 2.0.2

Find the running version in the window title, menu and Updates section. The menu groups the profile and route in one card. Advanced now has right-aligned switches and separate expandable sections for Transfer settings and Verification and cleanup.

Click the duck in the menu bar. The panel shows the selected profile and the actual route, for example “Fallback 2 · SSH”. Before connecting and after an interruption it shows “No active route”. Open the launcher for error details. The menu does not add your VPS address or login. Rename profiles that contain personal information before sharing your screen.

To reorder profiles without dragging, open **Priority and availability** and choose **Move up** or **Move down** in a profile’s context menu. These actions are also exposed to VoiceOver.

## Interface in 2.0

The window and menu use the duck from the app icon. In the menu bar a circle beside the duck means disconnected, three dots mean connecting, a checkmark means connected, a slash means waiting for the network and an exclamation mark indicates an error. Click the icon for details.

Controls wrap on narrow windows. On macOS 26 and later the profile bar and primary actions use Liquid Glass. Earlier systems and Macs with Reduce Transparency or Increase Contrast enabled use standard controls.

## Profile management in 2.3

- To remove one profile, disconnect, select the profile, click the trash icon next to the pencil and verify the name before confirming. This removes its settings and Keychain entries and disables references to it as a backup. VPS services, SSH files and other passwords stay intact. Removing the last profile creates an empty default profile.
- Under **Advanced → Transfer settings → Import**, compare current and incoming values. Uncheck changes you want to skip. **Undo last import** works for the current profile even after a restart. Later manual changes are preserved. The next import replaces the saved snapshot.
- **Diagnostics → Reset diagnostics** clears events, the graph, route and recovery counts, check results and the WebSocket host. The connection and traffic totals stay intact. New samples appear automatically.

If you delete the original profile and return to 2.2, an empty Default entry may appear. Deleted data stays deleted.

## First connection

On first launch the guide explains the route, opens connection settings and offers an HTTPS check. Start the editor separately. You can close the guide and reopen it under **Advanced → Connection guide**.

**Advanced → Transfer settings** saves automatic retries, retry count, quick launch, window hiding and disconnect on exit to JSON. On the other Mac, select a profile, disconnect, click **Import** and review the settings before applying them. Addresses, passwords, keys, bypass rules and automatic startup stay on the original Mac.

Click anywhere on a disclosure row or focus its header and press Space. Under **Advanced → Bypass proxy for**, enable **Loopback exceptions only** to ignore custom bypass rules on the next editor launch. Saved rules are retained. Child processes can ignore proxy settings.

After updating the editor, use **Advanced → Verification and cleanup → Verify Antigravity signature**. This checks Google's signature. Individual features may still be incompatible. Signature verification remains mandatory on launch.

Disconnect before using **Remove all profiles from Mac**. Confirming erases connection settings and profile Keychain items. General preferences, SSH files, exported JSON and VPS services stay in place.

## Language

The launcher follows the order in **System Settings → General → Language & Region**. It uses the first supported language, English or Russian, and defaults to English if neither appears.

Choose **Advanced → Language → System default / Русский / English**. The launcher remembers the choice on this Mac. Changing it leaves the editor, active tunnel and saved profiles alone. macOS controls the language of system prompts.

## Multiple servers in 1.14.0

Your existing profile is called **Default**. It keeps the original preferences and Keychain entries in place. To roll back, quit the editor and launcher and reinstall the previous DMG. Version 1.13.0 will see only the original profile.

1. Disconnect the proxy. Click **+** next to the profile, choose a name and connect manually. Each profile has separate bypass rules, fallback routes and Keychain entries. Save the password in Keychain for unattended password authentication.
2. Open **Priority and availability** and drag the profiles into order. **Check all** tests the primary routes and shuts down temporary tunnels. External SOCKS5 services keep running. If a profile is skipped, check its settings and connect manually.
3. **Connect by priority** keeps the first reachable route connected. When your preferred server recovers, disconnect and click again. Profile switching is locked during a managed editor session. Each profile retains its own reconnect rules. Drag two fallback routes to reorder them under Advanced.

## Automation

Enable **Advanced → One-click launch** after connecting your selected profile manually once. Pin SH Gravity Proxy to your Dock and use its icon to open the editor. The launcher checks the route and signature, starts Antigravity and hides its window. Starting the launcher at login also opens the editor. If the launcher window is already open, use the connect button. Open settings from the menu bar. Turning off one-click launch restores the individual options below.

**Quit launcher when Antigravity quits** stops the owned tunnel and quits the launcher after a normal exit of the editor it started. Closing an editor window may leave its process running. The launcher stays open on errors. External SOCKS5 services keep running. Both switches are per profile and excluded from JSON transfer.

These options are independent and off by default. Find them under **Advanced**.

1. **Open launcher at login.** Move the app to Applications first. If macOS requires approval, use **Open Login Items**.
2. **Connect when the launcher opens.** Connect the primary profile manually at least once in 1.12.0 or later. Changing the address, port or SSH key path requires another manual connection. For password authentication, save your password in Keychain. The launcher waits if macOS reports no network path. Reopening its window does not trigger a new connection.
3. **Launch Antigravity after connecting.** **Connect and launch** checks the route first, including configured fallbacks. An editor that is already running is left alone.
4. **Hide window after launching Antigravity.** Use the menu bar or Dock to reopen it.
5. **Disconnect proxy when Antigravity quits.** The launcher stops its own tunnel when the tracked session ends. External SOCKS5 processes keep running.

After your Mac wakes up, the launcher checks the active connection on the next monitoring cycle.

## Quick start

1. Install [Antigravity](https://antigravity.google/download) in Applications and quit it completely.
2. Open **SH Gravity Proxy** from Applications.
3. Choose a connection below. For password-based SSH, enter your VPS address, port, username and password. On first connection, compare the host key fingerprint with the one in your provider’s console.
4. Click **Connect proxy**. Once the route passes verification, click **Launch via proxy**.
5. When finished, save your work, click **Quit Antigravity**, then **Disconnect proxy**.

| Connection | What you need |
| --- | --- |
| SSH with password | An SSH server that allows TCP forwarding. The launcher creates a local SOCKS5 proxy and ignores your personal SSH configuration in this mode. |
| SSH with key or profile | A verified host key and an OpenSSH profile or key. Review the rules in your SSH configuration. |
| Local SOCKS5 | The port of a proxy already running on `127.0.0.1`. You manage its lifecycle. |
| Shadowsocks or Hysteria 2 | A connection link or SSH access to Ubuntu for the setup wizard. Both clients are bundled. |

## Routing and privacy

```text
Antigravity and commands that honor proxy settings
    └── local port on 127.0.0.1 · SOCKS5 / CONNECT
        ├── bypass list → Mac network
        └── selected transport → your server → destination
```

- You choose the server. There is no shared project gateway or launcher account. You can inspect the complete script before making any VPS changes.
- The launcher keeps traffic counters in memory. It does not record browsing history, request bodies or audio, or decrypt TLS. Saved secrets go into Keychain. Addresses, usernames, key paths and bypass rules stay in your Mac user preferences.
- On detecting a failure, the launcher closes active router connections and pauses the tracked session. It can switch transports on the same local port after verification. A failed route never triggers direct fallback.
- The source, setup and removal scripts, tests and version history are public. Contributions and bug reports are welcome. Keep configurations, server addresses, passwords, keys and connection links out of public issues.

## Upgrading to 1.10.0

Quit the editor and old launcher first. Saved profiles remain available. In **Advanced**, select the backup order again. Earlier versions stored only protocol names. The new queue also tracks addresses. If an address is hidden, click **Show address from Keychain**. Review the queue after changing an endpoint.

Hysteria update checks are disabled in the bundled client and newly installed VPS services. Updating the Mac app leaves existing servers unchanged. You can keep using a running legacy service and retrieve its profile again. Before the wizard can remove a legacy service or start a stopped one, [review and migrate its files](docs/legacy-vps.en.md).

## Checking for updates

On 1.10.0 or earlier, install the latest DMG manually. In 1.11.0, use **Advanced → Check now**. Starting with 1.11.1, the launcher checks for updates at launch by default. To opt out, turn off **Advanced → Check for updates at launch**. Updates respect your saved preference. GitHub sees the IP of the Mac’s connection outside the editor tunnel. The launcher sends no VPS credentials, settings or statistics.

When a release is available, choose **Update** or **Later** at the bottom of the window. End the session and disconnect the proxy first. Update downloads, verifies, replaces and relaunches the app. macOS may ask for write access. Move the app to Applications before updating.

[Sparkle 2.11.2](https://github.com/sparkle-project/Sparkle/releases/tag/2.11.2) checks Ed25519 signatures on the feed and disk image before extraction using the embedded public key. Update signatures do not replace Developer ID. The app includes the Sparkle license.

## Setting up your VPS

The wizard supports Ubuntu 22.04 and 24.04 with systemd on x86_64 or ARM64. Use root or an account with passwordless sudo. The installer verifies the server download checksum and creates a dedicated service. Allow the chosen port in your VPS and hosting provider firewalls yourself. The defaults are **28388/TCP** for Shadowsocks and **24443/UDP** for Hysteria 2.

1. Choose Shadowsocks or Hysteria 2 and click **Set up on VPS**. From the SSH form, use **VPS fallback** to configure a backup transport.
2. Enter SSH details or select a profile. Click **Show script**, review the target, port and script, then confirm execution.
3. Follow the server checks, download, service startup and route test from your Mac. The launcher replaces the profile only after the route passes and Keychain saves the credentials. If the test fails, the installed service stays on the VPS. Fix the issue and repeat setup with the same port to verify and reuse that service.

To import an existing connection, expand **I have a link**. Supported formats include `ss://` without plugins and `hysteria2://` or `hy2://` with a trusted certificate or its SHA-256 fingerprint. For **Local SOCKS5**, enter the port on `127.0.0.1`.

## Removing a VPS service

**Forget profile** removes only the local profile and its backup entry. The service keeps running and its key remains valid. To remove the service, do so before forgetting the profile.

Disconnect the proxy, then click **Remove from VPS** for the configured Shadowsocks or Hysteria 2 service. Review the SSH address, port and script before confirming. The script handles launcher-managed installations only. It checks the ownership marker, systemd unit and directory contents and stops on conflicts. Once the server confirms removal, the launcher clears the saved profile and backup entry. Firewall rules, SSH settings and other services remain intact.

## Connection statistics

The top of the window shows uploaded and downloaded data in decimal MB (1 MB = 1,000,000 bytes), elapsed connection time and, for SSH, confirmed connections. Counters track payload in both directions after proxy negotiation. Direct destinations, health checks and SSH/SOCKS headers are excluded.

Quitting the editor preserves the current totals. On disconnect or interruption, counters freeze until the next successful connection resets them. Statistics live in memory. In narrow windows, counters wrap onto two rows and the form scrolls while controls stay at the bottom.

## Diagnostics

If the check fails, look for the last successful step and a suggested action. The launcher distinguishes network availability, SSH, SOCKS5, CONNECT, TLS and the expected HTTP 204 response. Ambiguous failures show which response could not be confirmed.

Open **Voice and microphone** to compare the launcher’s permission with the last network check. The launcher cannot read the editor’s permission. The check neither requests access nor records audio. WSS is tested only with a host you provide.

In **Domain routing**, enter a domain or IP without a port. The launcher previews the matching rule for the next launch without DNS or network requests. For example, `*.office.example` includes both `office.example` and `a.office.example`. Third-party commands can interpret exclusions differently. The report excludes the entered address and microphone permission.

Open **Diagnostics** and click **Test connection** with a proxy connected. The launcher checks the transport, SOCKS5 handshake, HTTP CONNECT and HTTPS. It uses the existing SSH session to confirm login without requesting credentials again. CONNECT can succeed even if TLS or the HTTPS response fails.

The probes use the selected proxy and health-check domain. For CONNECT the launcher creates a temporary router on 127.0.0.1 without custom bypass rules and stops it after testing. WebSocket is skipped by default. To test a WSS handshake on your own server at port 443 and path `/`, enter just the domain without a scheme, credentials or path. The domain is used only for the manual test and is not saved in preferences. A successful handshake does not guarantee that the editor’s voice service works.

The chart shows the last 60 speed samples. HTTPS time includes connection setup and the response. Up to 100 events and a recovery count are kept in memory until quit. Use Reset diagnostics to clear local diagnostics. Choose **Preview report** before **Copy**. The report includes check results, event times and numeric metrics. It excludes addresses, usernames, keys, passwords and raw errors. Copied text remains on the system clipboard.

## Bypass rules

Edit **Bypass proxy for** and relaunch Antigravity through the launcher. For example, `*.work.example` sends `work.example`, `git.work.example` and `a.b.work.example` directly through the Mac. The proxy still handles `notwork.example`. You can mix domain suffixes, individual hosts and IP addresses. Loopback is already included.

The launcher supplies bypass rules to the browser and sets `NO_PROXY` and `no_proxy` for child commands. The local router also applies the list. Even if a command clears `no_proxy` and uses the proxy, matching hosts still use your Mac’s DNS and network routes, including your work VPN. Antigravity sandbox restrictions still apply. Matching varies by tool. For example, curl may include subdomains even without a wildcard.

Rules covering known sign-in, Antigravity API or health-check hosts are blocked. If launching becomes unavailable after upgrading, check broad entries such as `*.googleapis.com`.

The local port accepts SOCKS5 and HTTP/1.1 CONNECT tunnels to hostnames on port 443 for gRPC clients. A tunnel opens only after the selected route connects. TLS stays end to end. System location and account region stay unchanged.

## Connection loss and shutdown

The launcher verifies the route before declaring it ready. About every 10 seconds, it sends a credential-free HTTPS HEAD request through the proxy to `connectivitycheck.gstatic.com/generate_204`. It expects HTTP 204 without redirects. Two consecutive failures trigger interruption handling. SSH process termination is monitored separately.

Under **Diagnostics** (**Advanced → Route diagnostics** in 1.12.0), you can specify your own domain with a trusted TLS certificate and a 204 response to `HEAD /generate_204`. This check tests connectivity only. It cannot confirm your country or the availability of individual APIs. The loopback listener accepts up to 512 concurrent sessions. Other local processes that know the port can also use it and contribute to the counters.

On interruption, the router closes connections and the launcher pauses the editor it started and tracked child processes. The window shows the cause and latest error.

In **Advanced**, enable automatic reconnection, choose 5, 10 or 15 attempts per route and select up to two backups. For SOCKS5 over SSH, first configure Shadowsocks or Hysteria 2 as a backup. The launcher tries the primary route, then each backup in order, waiting 2–15 seconds between attempts. If a route requires input, such as a changed SSH host key, the launcher immediately moves to the next route. The session resumes only after verification.

A notification appears when recovery options run out, or immediately if retries and backups are disabled. **Stop retrying** returns control to you. Retries may reuse a password in session memory. Persistent storage is a separate choice.

In **Advanced → Backup profile**, choose a second profile with the same connection method and a different endpoint or SSH alias. Connect it manually first. For unattended password login, save that profile’s password in Keychain. Review the order and enable **Switch automatically**. This option is off by default.

The launcher tries the current profile’s routes first, then the selected backup profile’s primary route. It never follows the second profile’s fallback queue. Confirm the backup again after changing the endpoint, key path or bypass policy. SSH aliases are compared literally. Check their destinations manually if you edit your SSH configuration. The editor keeps its local port and session rules. If all routes fail, the session stays paused.

While on backup, the launcher probes the primary route about once per minute over a separate connection when unattended login is possible. After two consecutive successes, you can switch back manually. The launcher checks again before switching. In-flight requests may be interrupted.

Closing the window keeps the launcher and tunnel running. Click the duck in the menu bar for traffic and session controls. Use **Open launcher** or the Dock to show the window. Choose **Quit** or press ⌘Q to exit.

The launcher schedules a route check when the network changes. Automatic retries wait while macOS reports no network path. A Wi-Fi connection without internet access may still count as an available path and use the normal retry budget.

The launcher blocks quitting while a session is open. **Quit Antigravity** requests a normal quit so the editor can prompt you to save. For a paused session, reconnect or confirm a forced quit, which can discard unsaved work.

**Scope of protection.** Apps that ignore proxy settings may open direct sockets even before a failure is detected. Independently launched apps and children that detach before tracking begins are outside the launcher’s control. Blocking such connections system-wide requires a macOS network filter.

## Microphone

When you first use dictation or voice mode, macOS may request microphone access for SH Gravity Proxy because it launched the editor. Manage access in System Settings → Privacy & Security → Microphone. Antigravity handles audio capture.

## Building from source

Use the full Xcode installation with Icon Composer support. On first build, the script downloads official clients from GitHub and verifies pinned SHA-256 digests. Both clients ship in the Apple Silicon DMG. Run either command from the repository root.

- `./build.sh` builds and verifies `dist/Antigravity-Proxy.dmg`.
- `./build.sh --install` also installs or updates `SH Gravity Proxy.app` in `/Applications`. Reopen the launcher to use the new build. Set `ANTIGRAVITY_PROXY_INSTALL_DIR` to test installation in another existing directory.

Application sources live in `Sources/`. The build verifies the pinned SHA-256 of Sparkle. After building, run `bash Tests/test_update.sh` to test replacement and relaunch on an isolated copy. macOS may ask for Keychain access again after an ad-hoc rebuild.

### Maintainer releases

Run `./release.sh 1.12.0` with the next version from a clean main branch of the public checkout. Requires Xcode, Chrome, Python 3, gitleaks, authenticated gh, repository write access and the Sparkle key stored in Keychain under `sh-antigravity-proxy`. Keep a secure offline backup. Losing the key requires manual installation of a new trusted build.

The command bumps the build and download links, commits locally, runs tests and signs the release. It pushes main and creates a draft with the DMG, SHA-256 and appcast.xml. It verifies all uploaded digests before publishing as Latest. Release notes come from `docs/releases/<version>.md` or GitHub. On failure inspect main and the draft before retrying. Do not replace published assets.

## Tests

The build runs Swift routing and connection counter checks and verifies the app signature and DMG integrity.

- After building, run `.build.noindex/ProxyTransportTests profile-keychain-checks` to test two temporary profiles sharing a login and host. This creates and removes only test Keychain entries.
- After building, run `python3 Tests/test_proxy_transport.py` for routing, interruption, child process suspension, reconnection and shutdown. Add `--chromium` for domain tests in a temporary Chrome profile, `--ssh` for real SSH process failure against a local server with temporary keys, or `--layout` for narrow and standard windows in a macOS desktop session.
- After installation, run `python3 Tests/test_bundle.py "/Applications/SH Gravity Proxy.app"` for SOCKS5 startup, process cleanup and a temporary local Hysteria server. If the installer kept the old filename, use the path it printed.
- Run `bash Tests/test_vps_scripts.sh` for server tests with simulated services, downloads and sockets. Use a separate Ubuntu test machine for live installation checks.

## Trust and distribution

Set `SIGNING_IDENTITY` to a Developer ID Application certificate name for distribution signing. Optionally set `NOTARY_PROFILE` to a Keychain profile to submit the signed image to Apple for notarization.

The launcher verifies the Google app signature and identifier. It leaves system DNS, certificates and Antigravity files unchanged. Choose trusted SSH hosts and external proxies. Build and deployment scripts verify SHA-256 digests for GitHub downloads. You are responsible for keeping server software up to date.

## License

The project source is available under the [MIT license](LICENSE). The app bundles [shadowsocks-rust 1.25.0](https://github.com/shadowsocks/shadowsocks-rust/releases/tag/v1.25.0) and [Hysteria 2.14.0](https://github.com/HyNetworks/hysteria/releases/tag/app/v2.14.0). See [third-party licenses](Resources/ThirdParty).

This is an independent community project. Google distributes Antigravity separately. Names and trademarks belong to their respective owners. The launcher does not change account entitlements or service terms.
