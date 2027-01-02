# KikoFlu Unified Sources

This branch adds a source-agnostic discovery and playback layer on top of the existing KikoFlu player.

## Sources

- ASMR.one — reuses the existing `KikoeruApiService`.
- HentaiASMR — isolated HTML adapter.
- EroVoice — isolated Blogger-feed/HTML adapter with HTTPS → HTTP fallback.

A source failure must not make the other sources unusable.

## Search flow

`SearchResultNotifier` performs federated search for ordinary keyword/RJ queries. Advanced Kikoeru-only syntax containing `$` and direct VA/tag searches stay on the existing Kikoeru backend.

Results are normalized into `SourceWorkCandidate` and grouped into one logical `UnifiedWorkBundle`.

Deduplication rules are deliberately conservative:

1. Merge only when an exact DLsite-style RJ/BJ/VJ identity can be extracted and normalized.
2. Zero-padding differences in the same RJ/BJ/VJ identity are treated as the same work.
3. If no canonical identity is available, keep results namespaced to their provider/local id even when title and creator/circle match.

False merges are more damaging than duplicates, so title/creator similarity is never sufficient by itself to combine works.

## Home browse order

An empty query with one source keeps the first occurrence of each identity in
provider order. Release dates are not upload positions. Keyword search and
cross-source results still rank by mirror count and then release. ASMR.one
alone defaults to the website's Newest (`create_date desc`). An explicit
saved sort, including release date, takes precedence.

JapaneseASMR tries live archive cards, then the public reader. Only a failed
start can open the bundled snapshot, with degraded health; later live failures
never splice in snapshot rows. HentaiASMR counts RJ-linked works, excluding
non-work posts. Its numbered browse and search URLs use `/page/N` without
a trailing slash. Redirects stay disabled. If a later archive request fails,
an already populated page is shown as degraded; refresh restarts a short page.
ASMR+18 combines each round of Boys, Girls and All Ages in
that order; the site exposes category sections, not a verified global timeline.

These variable-size catalogs buffer visited rows for navigation. Their totals
are lower bounds while a next page is advertised. Requests are bounded per
load, not proportional to the page number. Refresh starts a new traversal.

## Playback flow

The unified detail page resolves a source before handing tracks to the existing KikoFlu audio player.

Source priority in Auto mode:

1. ASMR.one
2. HentaiASMR
3. JapaneseASMR
4. ASMR+18
5. ASMR Hentai

EroVoice is download-only for remote resources. Confirmed browser downloads
and manually picked files belong to the original work. Local audio is
playable offline. Android queues ZIP/RAR audio extraction automatically after
a new download or import. Progress, cancellation, retry and optional removal
of the archive are in Downloads and Resource Files. Jobs run sequentially
in the app process, not in the browser. After process death, use **Extract
audio** on the retained archive. Extraction streams with libarchive-android into generated scratch
names, checks audio tracks and file signatures, and publishes by content
identity. Limits per operation: 3 nested archives below the root, 4,096
entries, 512 audio files, 4 GiB expanded, 256 MiB free reserve. Encrypted
members, links, traversal and invalid audio fail the operation. Only after
success can the user remove the Downloads copy; the picked source stays put.

Single-volume fixtures cover stored RAR4/5, compressed RAR4 with Windows
Unicode names, and compressed solid RAR5. The RAR4 reader requests UTF-8
and decodes the returned bytes strictly. Otherwise conversion from UTF-16BE
can fail on the first header, before any audio is read. Retry a completed
download with **Extract audio** after updating, without reopening the link.

RAR5 fixtures also cover Quick Open and recovery records. libarchive 3.8.1
fails on the recovery service record after decoding all files. Only a
recognized trailing RR (optionally preceded by QO) and end marker with
verified header CRCs can terminate the read early. Recovery data is not
used for repair. Published RAR4 and RAR5 members require independent data CRC
checks, including stored entries where the decoder can return EOF without
checking. Multi-volume archives, solid RAR4, RAR5 dictionaries above
64 MiB and audio with only a BLAKE2sp checksum are not supported.

Alternatively, **Choose extracted folder** reads a selected Android
document tree once. No write or persistent grant is requested. Both paths
keep relative folder names for display in Resource Files, separate from
generated disk names. Existing imported tracks regain their folder on
re-extraction without changing their content key or playback progress.
The tree previews local JPEG/PNG/WebP/GIF/BMP (up to 16 MiB) and UTF-8
TXT/MD/SRT/VTT/LRC (up to 2 MiB). Unsupported bonuses, system icons and
`desktop.ini` are skipped. Original files stay in place.

The isolated Android link browser offers **Block ads in the download browser**.
It starts off, applies only to the selected site for the lifetime of the tab,
and can be turned off from the same menu. Reload to apply a change to a
loaded page. The local rules match only documented third-party
[AdSense](https://support.google.com/adsense/answer/9190028) and
[Google Publisher Tag](https://developers.google.com/publisher-tag/guides/general-best-practices)
script endpoints. No external filter list is bundled or fetched. Main pages
and file downloads are exempt. Requests without a referrer matching the
top-level site are left alone. The filter does not cover same-site ads or
all requests and redirects made by WebView.

The same browser has an optional **User Scripts** menu.
Create a script, paste shared code or a link, pick a `.user.js` file, or
preview a direct HTTPS `.user.js` URL or GreasyFork script page. A page
resolves via the public JSON API to the same ID on `update.greasyfork.org`.
Requests use the download route without account headers, cookies or redirects.
Install and edits start disabled. Updates require a manual preview of both
versions, including origins, domains and grants. If older metadata no longer
parses, only that script is disabled. Its source remains available to edit,
and enabling it requires another review. The original URL is offered
first; local scripts may suggest a direct `@downloadURL` or `@updateURL`.
The user must submit the URL. Source and site preferences live in private
no-backup storage, outside portable exports, since code can include secrets.

The preview distinguishes metadata support from successful execution.
`@match` and `@include` support HTTPS, wildcard schemes (HTTPS only), exact
and wildcard hosts, and path globs. Wildcards never register wildcard origins
in WebView. Select up to 32 additional exact sites before enabling. Review
the permission delta when updating. Account sites are always excluded.
The preview lists omitted positive patterns. If all declared site patterns
are rejected, the source can still be saved for inspection, with no origins
or library downloads. Unsupported `@exclude` or `@exclude-match` rules also
block activation. `@include` and `@exclude` accept a bounded subset of
anchored URL regexes: fixed
alternatives, simple subdomain prefixes, fixed negative lookahead and limited
wildcards. Arbitrary repetitions and backreferences are unsupported.

Review each HTTPS `@require` before use. Downloading needs a separate tap;
the preview shows the URL, size, SHA-256 and code. No redirects or arbitrary
queries (only numeric version parameters). Saved copies are checked on restore,
run in declaration order and are never silently refreshed. Budgets: 1 MiB per
source, 8 libraries per script, 3 MiB total including libraries, 12 scripts,
128 accepted patterns, 8 regexes, 32 omitted rules and 64 grants per script.
URLs over 4096 characters do not run scripts. Each enabled script crosses
the platform channel once for all its sites.
The indicator counts enabled matching rules once per script, not successful
executions. The user can inspect source before granting all listed domains.
Start/end/idle correspond to document start, DOMContentLoaded and a task
after load. Supported grants include `none`, `GM_addStyle`, `GM_info`,
`GM.addStyle`, `GM.info` and limited legacy and modern helpers:

- `getValue`, `setValue`, `deleteValue` and `listValues` use JSON in site
  storage, keyed by namespace and name (32,768 characters). Site-visible,
  not a secret store. Clearing browser data removes values, not scripts.
- `registerMenuCommand` and `unregisterMenuCommand` use an in-page menu.
  `setClipboard` and `openInTab` queue visible actions (three each per
  script per document). Each requires a trusted tap. Copy uses the web
  clipboard if available. HTTPS links use the **current** tab, not popups.
- `window.onurlchange` observes history and hash events. URL changes do not
  unload already running page code. Safe mode mutes the site and reloads.
- `@grant unsafeWindow` supplies the current page's `window` as a local
  argument to the script and its reviewed libraries. The link browser checks
  the top frame, approved HTTPS origin and URL rules again at injection.
  No global alias, sandbox escape API, native bridge or extra network access
  is installed. The script can read and change page data and functions;
  avoid entering secrets. This is not full userscript-manager emulation.
- `GM_xmlhttpRequest` / `GM.xmlHttpRequest` use browser CORS, anonymous HTTPS
  GET, no custom headers or redirects, text/JSON only. Current host plus
  up to 16 declared exact `@connect` sites; wildcard access is denied.
  Limits: 12 requests per script/document, 10 seconds, 256 KiB per response.

No auto-update or privileged JS bridge. Scripts run in the site's JS
environment, not a security sandbox. They can alter or transmit page content;
the helper limits do not restrict ordinary page JS. CSP may block execution.
Use trusted scripts only. The last issue is a category, never raw exceptions
or URLs. Page reports are untrusted. A supported multiprocess WebView is
required: if Android reports a hung script-bearing page, the browser mutes
its scripts and requests renderer termination. This is not a CPU quota.
Manual list export includes site preferences. Include code only by explicit
choice. Libraries and site storage are excluded. Imports stay off and require
matching source hashes for settings-only rows. See
[VPN routing](ANDROID_VPN.md#erovoice-download-browser).

Automatic mode tries playable mirrors until one produces a usable audio track. An available manual choice stays selected even when it fails or returns no audio. If a work lacks that choice, automatic resolution applies only to that work; only an explicit selection changes the saved preference. History resumes its recorded source. The existing player, queue, speed controls, sleep timer and background playback are reused instead of introducing a second player.

Fallback currently happens while resolving/loading a work. Mid-track network failure does not silently switch to a different provider because track alignment and playback-position equivalence cannot be guaranteed safely without additional validation.

## State and identity

Unified identity is provider-order independent. Exact RJ identity maps to the numeric RJ id used by legacy Kikoeru/ASMR.one state, so History/Favorites/playlists that already key by `Work.id` keep the same identity in the normal RJ case. BJ/VJ and provider-local works use deterministic namespaced negative ids to avoid collisions and source-order changes.

`UnifiedSourceRegistry` is keyed by both stable `Work.id` and canonical key. Old development ids are retained as in-memory aliases when encountered. Normal All/Popular/Recommended grids opt out of unified rendering, so a prior federated search cannot accidentally turn a normal Kikoeru card into a unified card merely because an integer id is present in the registry.

Multi-source references are persisted only for works the user actually opens or plays. On restart the resolver hydrates those mirrors before detail/playback resolution, preserving fallback availability without permanently caching every search result.

## Health isolation

Each source reports `HEALTHY`, `DEGRADED`, `BROKEN` or `UNKNOWN` at the adapter layer. Federated search catches source-specific failures independently; a broken EroVoice or HentaiASMR request does not discard successful ASMR.one results, and vice versa.

ASMR.one health probes the configured API rather than generic device connectivity.

## Network notes

The existing Android project already permits clear-text traffic, and the existing iOS configuration already allows arbitrary network loads. EroVoice therefore can attempt its HTTP endpoint when HTTPS is unavailable without adding broader permissions in this branch. Those broad settings predate Unified Sources and are intentionally not tightened here because KikoFlu also supports user-configured/local HTTP Kikoeru servers.

## Runtime verification boundary

ASMR.one uses the established API path already used by KikoFlu. HentaiASMR's current public catalog exposes RJ-linked work pages, matching the adapter's catalog parser. Work-page media markup remains isolated behind its adapter because it can change independently of KikoFlu.

EroVoice is treated as optional and fail-closed. When its HTTPS/HTTP endpoint or Blogger feed cannot be reached, its search/health state becomes unavailable while ASMR.one and HentaiASMR continue independently.

## Promotion gate

Do not merge this branch to `main` merely because source parsing compiles. Before promotion, require:

- focused unit tests green;
- Flutter analysis green for touched code;
- Android build/smoke test green;
- search test where one provider is unavailable;
- duplicate RJ test across at least two providers;
- playback test from each currently reachable provider;
- confirmation that existing ASMR.one-only search/player behavior still works.

The original full multi-platform `Build test` workflow must remain present. Development-only focused/test-signing workflows must not be promoted into `main` unless explicitly adopted as a permanent CI policy.
