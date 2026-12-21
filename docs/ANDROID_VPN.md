# Hiraukan VPN on Android

Open **Preferences → Hiraukan VPN** next to Proxy, or open advanced login settings.
Hiraukan does not operate VPN servers. Import a WireGuard `.conf` from your
provider or copy its contents and choose **Paste config manually**. For Proton,
see the [official download instructions](https://protonvpn.com/support/wireguard-configurations).
The label is yours to edit; the country code shown next to the IP is an exit
location reported by Cloudflare, not a guarantee about the server.

## Routing

- **Direct** means no HTTP proxy. Select it explicitly before connecting or
  checking the IP. **System** and **Manual** remain available with the VPN off.
  Proxy chaining is not supported. A proxy on the bound Android network
  prevents verification.
- Only one peer is supported. Use a numeric endpoint with a port, an IPv4
  interface address, DNS IPs, and `0.0.0.0/0`. Include `::/0` if using IPv6.
  Numeric endpoints avoid a pre-tunnel DNS request. Split routes, multiple
  peers and app lists are rejected. The Android allowlist contains only the
  installed flavor's package. Android can replace another VPN in this profile.
- The app uses the [WireGuard Android tunnel library](https://repo.maven.apache.org/maven2/com/wireguard/android/tunnel/1.0.20260102/)
  (Apache-2.0), its userspace Go backend and Android `VpnService`. The
  transport and the scoped download connections below use protected sockets. No root tools are
  required. The service runs in the foreground with a notification; Android
  always-on mode is not supported.
- Changing routes closes the Dart HTTP pools used for sources, covers,
  captions, updates, cache and downloads. It stops remote Media3 playback,
  including HLS, and pauses pending and active downloads. Resume manually.
  Existing origin, redirect and credential rules still apply.
- The Android process is bound to the VPN network. Before enabling app traffic,
  Hiraukan requires the matching VPN network, a successful HTTPS request to
  `www.cloudflare.com/cdn-cgi/trace` on that network and an increase in the
  current tunnel's received bytes. Cloudflare sees the public IP. No account
  headers or config are supplied. Checks run on connection, about once a
  minute while active, and on request. Failure of this endpoint can also
  block a working tunnel. There is no automatic direct retry.
- Android `onRevoke` (including takeover by another VPN) releases the binding,
  clears the intent marker, stops the foreground service and reports Off.
  Ordinary loss of the bound network leaves the process pinned to the disconnected
  network. An on-device intent marker keeps the app gate closed after process
  death until retry, a new selection, or an explicit **Turn off VPN**.
  The switch shows On only for a verified connection. Failure is distinct
  from Off: the guard is still closed. The foreground notification keeps the
  name **VPN Iraukan** and changes from Connecting to Connected after proof.
  Expand it and choose **Matikan VPN / Turn off VPN** to disconnect without
  opening Hiraukan. The selected profile stays in place. Tap the notification
  body to open VPN settings after unlocking the app. Back returns to the main
  screen instead of reopening an old browser page.
  This is an app-level guard, not Android's system-wide lockdown. External
  browser links and the original document provider are outside the app.

## EroVoice download browser

Search and work details keep the app route. With the internal VPN connected,
the link WebView and confirmed file requests use HTTPS CONNECT on loopback.
The listener checks the caller UID (Android 10+), accepts only public host
names on port 443, and uses DNS and protected sockets on a validated non-VPN
network. TLS is still between the client and the site. The WebView proxy
override affects all WebViews in the process; this is currently the only
one. Do not add an account WebView to this process under that assumption.
Devices without the required APIs offer the external browser instead.
With the internal VPN off, Android chooses the default network, including
an external VPN if its policy covers the app. This does not assert the route
of WebRTC, speculative requests or every WebView subsystem.

Confirmed downloads start without cookies. If the user opts in for this
file and the original URL returns 401/403, the open tab can supply one
Secure, host-only, nonpersistent `download_session` (or `__Host-` variant)
matching the URL. This requires WebView cookie attributes and the same
top-level host. No generic login cookies, parent-domain cookies, account
keys, redirects or default profile. No assumption that a particular provider
uses this cookie. A denied link may instead require reopening the host.

During a GET, the proxy bounds upstream inactivity, not the time since the
last client write. On a mid-body socket close with verified identity the
client tries once to resume at the saved offset. Automatic and manual resume
both require a matching 206, range, length, final resource and strong ETag.
A changed or unsupported response requires an explicit restart. Reopen the same link after process death;
session URLs and raw validators are not saved. Progress actions use the
existing optional notification setting. Tap to open Downloads; actions pause
or cancel an active job. No signed link or cookie is placed in a notification.

## Secrets

Android reads the selected document or clipboard only on request. The Flutter
channel carries labels, IDs and status, not WireGuard keys or file contents.
The vault uses AES-256-GCM with a fresh IV and a non-exportable Android
Keystore key. The ciphertext and intent marker live in `noBackupFilesDir`,
outside portable backup and log export. There is no cloud sync or key recovery.
Uninstalling or losing the key can make the profiles unrecoverable. Keep the
original document secure and clear the clipboard after paste. Encryption at
rest cannot protect plaintext in a compromised running process.

## Device acceptance

Use a disposable profile and a separate test device or installation. Record
the commit, build variant, device and OS. Never attach configs, addresses,
authorization headers or raw captures to a report.

1. Try both import paths, rename a profile and reject broken or split routes.
2. Deny permission, then grant it. Verify no provider request leaves directly
   during the prompt, on denial or after a cold start with the marker set.
3. Compare the IP and country before and after. Confirm another app is outside
   this VPN. Check both IPv4 and IPv6, DNS, and the blocked-check case.
4. Search, open details and load covers on all six sources. Check subtitles
   and the update path against network observations, not just the status card.
5. Play remote audio and JapaneseASMR HLS, including segment requests.
6. Download and retry a file, including EroVoice. Verify its size and playback.
7. Switch profiles, turn off and remove the active profile mid-transfer.
   Verify no duplicate tunnel, truncated completion or unexpected resume.
8. Rotate, background, turn the screen off, switch Wi-Fi/mobile, kill the
   process and reopen. Check the notification and actual egress at each step.
9. Compare observed egress for catalog, link WebView and final file. Replace
   the VPN with another app. Confirm Off in settings and browser, dismissal of
   the VPN notification and default-network egress after reload and resume.
   Test ordinary network loss separately; it must not clear VPN intent.
10. Inspect backup/restore and logs for a synthetic canary, never a real key.
