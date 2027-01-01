# Suchi Companion architecture

Suchi Companion is a Flutter client for capturing documents and using a
self-hosted Suchi archive. Flutter owns the shared Android and iOS interface.
Native adapters own camera/scanner integration, protected platform storage,
sharing, and file viewing.

The application ID is `page.suchi.companion` on Android and iOS. The iOS Runner
and Share Extension share `group.page.suchi.companion`. Platform channels use
the `page.suchi.companion/` prefix with `pairing`, `documents`, `scan`, `share`,
`folders`, `storage`, and `layout` suffixes. Android targets API 36 with API 31 as its
minimum. iOS targets iPhone and iPad with iOS 26.0 as its minimum.

## Ownership

| Concern                               | Owner                                                                                       |
| ------------------------------------- | ------------------------------------------------------------------------------------------- |
| Startup, dependency lifetime, cleanup | `lib/main.dart`, `lib/app/app_services.dart`                                                |
| Navigation and archive refresh        | `lib/shell/shell.dart`                                                                      |
| Origin validation and sessions        | `lib/auth/session_controller.dart`, `server_origin.dart`, `credential_vault.dart`           |
| Pairing links and native QR input     | `lib/auth/pairing_link.dart`, `pair_screen.dart`, native `PairingChannel` adapters          |
| HTTP contracts and response bounds    | `lib/api/suchi_client.dart`, `api_models.dart`, `api_error.dart`                            |
| Capture, queueing, and upload         | `lib/scan/scan_capture_controller.dart`, `scan_queue_store.dart`, `upload_coordinator.dart`, `background_upload.dart` |
| Share and picker intake               | `lib/share/`, `ScanQueueScreen`, native `ShareChannel` adapters, `ios/Shared/`              |
| Folder import                         | `lib/folders/`, native `FolderChannel` adapters                                             |
| Archive screens and document detail   | `lib/documents/`, `lib/inbox/`, `lib/search/`, `lib/detail/`, `lib/trash/`                  |
| Saved Views                           | `lib/search/saved_views.dart`, shell-owned `SavedViewController`                            |
| Workflow and date approval review     | `lib/approvals/`, shell-owned `ApprovalsController`                                         |
| Offline documents                     | `lib/offline/offline_document_store.dart` and native document channels                      |
| Settings and adaptive presentation    | `lib/more/`, `lib/widgets/adaptive_layout.dart`, `lib/app/display_environment.dart`, native iOS `LayoutChannel` |

Screens own their loading, paging, error, and selection state. The shell passes
explicit revision counters after successful mutations. Opening and closing a
document does not refresh lists, which preserves loaded pages, scope, sorting,
and scroll position. Async callbacks verify their client, account identity, and
widget lifetime before publishing state.

`AppSettingsController` stores device-wide appearance, document-row density,
and capture mode in Drift. `SuchiColors` supplies the shared light/dark palette,
and motion helpers honor reduced-motion settings. More owns focused settings,
privacy and About sheets. More and the archive headers share an account
sheet that dismisses on identity changes. Only the verified origin is opened
externally.

The shell keeps document detail navigation separate from the Search stack.
Saved Views open over Search without replacing the Documents tab. Both stacks
survive resizing with their loaded pages, filters and scroll position. Compact
windows use the bottom dock; system-reported vertical controls move navigation
to that edge; regular-width windows use a rail. Document destinations split
into master and detail panes at 720 logical pixels. Search uses the full
workspace until a Saved View or document opens. Physical display divisions
still take precedence.

On iOS 27.1+, `LayoutChannel` maps UIKit reserved layout regions and the
vertical-bar edge into immutable Flutter display state. Native and Flutter
sources are merged into `MediaQuery.displayFeatures`; malformed or stale native
payloads fail closed. A display division defines the exact document master and
detail panes. Edge occlusions inset chrome and content without inventing extra
margin. Older iOS versions report no native regions and retain size-based
adaptation.

## Language

Both Flutter app roots use `AppLocalizations` generated from `lib/l10n/`.
Widgets read `context.l10n`; notification code without a widget tree resolves
the device locale against the same list. English is the fallback. Native
prompts and the iOS share extension use platform resources and do not start
Flutter to translate a message.

Controllers retain error codes or message builders, not translated sentences.
The upload queue can resolve a saved failure in a later session. Server detail,
document content, API values and ISO language codes are not translated.
See [Adding a language](DEVELOPMENT.md#adding-a-language).

## Trust and account boundary

Pairing calls `/api/handshake` without credentials and verifies the resulting
mobile token with `/api/whoami`. An explicit `mobile_contracts` response must
include `suchi-companion-v1`. Product identity, required mobile scopes, user ID,
and filing-system ID are validated before credentials are stored. App and server
release numbers do not define wire compatibility.

`ServerOrigin` requires HTTPS in profile and release builds. Debug builds may
use localhost or private-LAN HTTP. Redirects are refused, and credentials are
never sent until the unauthenticated origin check succeeds. Platform secure
storage contains the token and a bounded verified user snapshot; passwords and
pairing codes are never persisted.
The snapshot can include a filing tree name for display. It never identifies
an account or replaces the filing-system ID.

An account identity is the normalized origin, server user ID, and filing-system
ID. Capture, imports, queued uploads, downloads, offline files, Saved Views, and
in-memory readers bind to this tuple. Identity changes invalidate async work and
prevent files or results from being adopted by another account.

A verified snapshot permits `SessionState.offline` only for network and timeout
failures. Authentication rejection, redirects, invalid origins, malformed
responses, or missing scopes fail closed. Offline mode provides Documents,
Scan, and More without constructing an authenticated API client. Inbox, Search,
and Trash return after **Retry** completes a fresh anonymous handshake and
authenticated identity check. Connectivity alone never starts uploads.

Sign-out pauses account work, quarantines verified offline directories, and then
deletes the credential. A credential-deletion failure rolls the quarantine back
and restores the session. A cleanup failure after credential deletion keeps the
data inaccessible and exposes it only through confirmed storage cleanup.
Queued uploads are never deleted as a side effect of sign-out.

### Pairing inputs

`PairingLink.parse` accepts `suchi://pair?v=1&server=<encoded-origin>&code=<one-time-code>`
or HTTPS-only `v=2` with one additional `cert_sha256` parameter (64 lowercase
hex digits). It rejects unexpected or repeated parameters, outer userinfo,
ports, paths, and fragments. The user confirms the normalized server, any
certificate fingerprint and the device name before the first request.

`SuchiClient.forPairing` uses platform trust for v1 and manual sign-in. For
v2, an isolated TLS context with no trusted roots accepts only the paired
origin's exact, in-date leaf certificate (SHA-256 of DER). The fingerprint
comes from the trusted link, not a network probe. Secure storage keeps it
with the token. Session restore and background uploads use the same check;
a mismatch blocks the connection rather than falling back to system trust.
Renewal requires a new pairing. `make api-check` exercises both paths against
local Suchi handlers, including a self-signed TLS server.

Android uses Google Play services Code Scanner with auto-zoom and install-time
`barcode_ui` delivery. iOS uses AVFoundation. QR contents are returned as text;
native adapters do not open URLs or handle account credentials. Device-name
lookup is time-bounded and introduces no hardware identifier or local cache.
Paste reads the clipboard only after an explicit user action. Manual pairing
stays available when camera, scanner, device-name, or clipboard access fails.

## Capture, import, and upload

The Scan dock starts the saved Scanner or Photo mode. Long press opens the mode
picker without starting capture. Native capture writes protected local files,
then Dart validates and stages them in the SQLite-backed queue before
acknowledging handoff.

Android document scanning uses Google Play services ML Kit for page capture,
edge detection, perspective correction, rotation, filters, and review. Android
copies scanner content-provider results and full-size camera output into the
protected capture store on a dedicated serial I/O thread before replying to
Dart. iOS uses VisionKit for document scanning and the system still-camera
picker for Photo. Neither platform writes captures to the user's photo library.
Photo pages enter the shared PDF, OCR, recovery, and upload pipeline.

Android Photo uses a non-exported `PhotoCaptureProvider` and a single full-size
output URI. URI grants are revoked on return. A valid interrupted photo can be
recovered on activity resume; empty, invalid, linked, oversized, or out-of-root
files are refused. Capture receipts hash resolved directories and commit
atomically with queue staging.

Files, Photos, Android sharing, and the iOS Share Extension use one inspected
import boundary per platform. An in-app picker records its UUIDv4 batch ID,
creation time, and account identity before native UI opens. Native adapters
allow at most 20 PDF or image items, require positive byte counts, cap each item
at 64 MiB, and request no broad photo or storage permission. Each receipt becomes
durable before native bytes are discarded. Unsupported items are reported.
Claims without native data expire after 24 hours; a retained native batch keeps
its assigned owner.

On iOS the app shares only a digest of the verified origin, user and filing
system with the extension. The digest follows the paired session, not upload
availability: offline restoration keeps it, sign-out and expiry clear it.
The extension snapshots it before copying files,
then requests a separate background processing task after saving the batch.
This request survives an empty upload queue. Bound shares use the queue's
after-first-unlock protection. The worker checks the upload permit and server
identity before importing matching shares through the regular receipt path.
Unpaired shares need explicit assignment in the foreground. If iOS declines
the request, the next foreground pass still imports the saved files.

Folder import reads one user-picked folder at a time. Android keeps a persisted
read grant for an `ACTION_OPEN_DOCUMENT_TREE` tree; iOS keeps a security-scoped
bookmark for a Files folder. Neither requests broad storage access. Native
adapters list supported extensions from the server handshake's
`upload_formats`, skip hidden, linked, empty, over-64 MiB and undownloaded iCloud
files, stop at 10,000 entries, and hash or copy one entry at a time. Entry
references are checked against the picked folder.

`FolderImportController` stores each folder as JSON in `AppSettings`
(`import_folder:<id>`) with its account identity and a `size:mtime:sha256` cache
keyed by relative path, so a rescan hashes only new or changed files. A scan
skips hashes already in this account's queue and asks
`POST /api/documents/hash-lookup` about the rest; trashed documents count as
known. Adding a folder saves its grant without listing or hashing files.
Enabling auto-import records the files already present without queuing them.
Importing those files requires a separate preview and confirmation. Only new
relative paths are eligible. Import copies a file to
`suchi-folder-imports/`, stages it as source `folder` with its expected size and
hash, then deletes the copy; at most 20 folder rows wait in the queue at once.
Staged rows keep uploading in the background; unstaged files return on the next
check. App launch and resume complement one periodic Android WorkManager or
iOS background refresh task. The headless engine uses the same folder and
storage adapters, verified account and upload permit as foreground work.
The OS controls timing; locked or unavailable files can wait for another pass.

After a folder is added, removed or scanned, Companion replaces this pairing's
folder list with `PUT /api/device-folders` (names and scan times only) so the web
app can show it beside the server's watched folder. Folders belong to one
account: `SessionController.onAccountEnded` forgets them and releases platform
access after sign-out or when the server rejects the pairing.

`ScanQueueStore` is the sole durable upload path. Its database, journals,
payloads, OCR text, and recovery manifests share a protected, backup-excluded
directory. Schema and recovery manifest version mismatches fail explicitly and
leave files untouched. Unassigned files require explicit assignment, and
foreign-account rows stay durable but hidden.

`UploadCoordinator` sends durable idempotency keys and distinguishes byte
transfer, server acceptance, processing, filing, duplication, and failure.
Network loss pauses work. Failed items stay until the user retries or discards
them. Successful history and deduplication receipts are limited to the newest
20 and 30 days. The shell observes account-scoped completion transitions to
refresh archive lists without treating historical results as new activity.
Live processing labels are account-bound and transient. Both extraction and
classification must finish, including on split children. Server pause and
status-check failures are distinct from failed processing.

Android schedules WorkManager after the app backgrounds. On iOS, a queued
user-started batch shares one continued-processing task. The app registers its
exact queue identifier at launch, before any foreground submission. The
lifecycle waits for that submission before
pausing the foreground coordinator. iOS background processing remains the
system-controlled retry fallback. Both paths start a headless Dart isolate that
reuses `UploadCoordinator`, performs an anonymous handshake before sending
credentials, verifies identity, and processes only rows matching the verified
stored account. A durable permit stops work on identity transitions, and a
SQLite lease prevents foreground and background isolates from processing the
queue concurrently. Interrupted work stays queued.

## Archive and document state

Inbox, Documents, Search, Saved Views, and Trash use server-authoritative
metadata and permissions. List requests do not download document bodies.
Documents sorting resets paging while retaining its filing scope. Saved Views
include shared rows from the paired filing system. A row with `owner_id`
belongs to someone else and cannot be deleted in Companion. Views apply
complete typed filters; unsupported filters stay visible but cannot run.
The optional coverage window controls display, never list membership. The
checklist reads a year for a Saved View or a one-time query. Search and Compare
load counts as tracker rows appear. Search combines one or two calendar years
for a strip of up to 12 saved months. It reuses the selected year's counts
for the checklist and clears them on a Saved View refresh or a change of
local month. Each year checks for session expiry independently. Only opening a
bucket requests document IDs and titles. Counts, passage highlights and loaded result
navigation are transient and discarded on account changes.

Inbox uses full horizontal gestures for File and Trash. Online Documents rows
use the same gesture model: a full right swipe saves or updates the offline
copy, and a full left swipe opens confirmed removal when a copy exists. Rows
without an offline copy do not accept a left action.

**Offline documents** is a Documents scope backed entirely by verified local
manifests. A full left swipe opens removal confirmation. A partial left swipe
keeps a tappable Remove action visible. Offline rows never contact the server
to open or remove a local copy.

Document detail loads metadata first. Opening, original-file sharing, link
creation, extracted-text reading, and email previewing are separate bounded
requests. Admins and accounts with `share_links` can create Network links.
Only a live `whoami` response advertising `public_share_available` enables
expiring Public links. Native handoff contains text and the recipient URL,
never credentials. Editing title, language, filing, sensitivity, or tags reloads
authoritative detail and verifies each bulk-edit result. Tag creation is not a
mobile operation. Sensitivity changes conceal revealed content before the next
frame.

**Calendar dates** opens `lib/detail/document_calendar_sheet.dart` on demand,
only for online documents with date access and any required reveal. The sheet
reads accepted day facts for that document from `/api/intelligence/`. It retains
no evidence, excludes rows without a review time and rechecks access, sensitivity
and the chosen date before handoff. It closes on backgrounding or account
changes. `calendar_export.dart` builds one all-day event with a private link
from the paired origin and filing-system code. `DocumentFiles` stages its
`.ics` file for the same protected open/share channels as document exports.
Companion neither requests calendar permission nor schedules notifications.

The shell-owned `ApprovalsController` loads every task returned in the server's
`approval_tasks` list and pending date intelligence independently for the active
online account. `counts.approvals_open` excludes claimed rows. Inbox adds
only the open approvals not already shown to the loaded reviews and dates.
Document-change tasks render title, filing category, tag,
correspondent, language, and custom-field proposals. Other workflows render
their prompt and exact server-provided choices. Inbox shows one manila approvals
card above its document list only while reviews are pending. The approvals route
captures its originating identity and client, removes itself on an account
transition, and never publishes late reads or mutations from a previous
account. Rows remain until a mutation is confirmed; stale or conflicting
reviews trigger an authoritative reload. Secondary context stays collapsed by
default, while actions remain visible.

`message/rfc822` previews receive bounded authenticated HTML from Dart and load
it into a credential-free WebView. JavaScript, navigation, forms, frames, and
remote resources are disabled by a restrictive CSP. Email HTML stays in memory
and is cleared on Hide, backgrounding, memory pressure, disposal, or identity
change.

`lib/detail/document_text_screen.dart` fetches extracted text only after the
reader opens. It shares the API's 8 MiB JSON limit and pages at 12,000 UTF-16
units without splitting surrogate pairs. Text is rendered literally and kept
only in memory. Sensitive metadata and server-side reclassification require
explicit confirmation.

## Offline files and storage

`OfflineDocumentStore` owns `suchi-offline-documents` in protected,
backup-excluded application support. Each committed `offline-<UUID>/` contains
one payload and a bounded versioned manifest with account identity, remote
metadata, response MIME type, filename, byte count, SHA-256 digest, and save
time. Startup follows no links, rehashes payloads, discards malformed entries,
and selects one verified copy per document.

Downloads are account-bound, cancellable, and capped at 64 MiB. Payload and
manifest are flushed in staging before an atomic directory rename publishes the
copy. A failed update leaves the committed copy intact. The app defines no
aggregate offline quota. Camera, picker/share, queue, PDF composition, export,
and offline writers reserve 512 MiB of free space before publication.

Temporary document exports live under protected application support, are capped
at 64 MiB, and use the current document title with a MIME-accurate extension for
native open and share surfaces. Unsafe filename characters are removed. Exports
are removed on failure, cancellation, sign-out, startup, or after 24 hours.
Native document channels accept only regular non-linked files at the expected
depth beneath export or committed offline roots. Android shares read-only
FileProvider URIs; iOS uses Quick Look and the share sheet. Recipient apps may
keep their own copies.

**Privacy & storage** reports account, quarantined, device-wide offline, queue,
and free-space totals. Offline cleanup requires confirmation. Queue items remain
individually managed in Scan. The pairing screen exposes confirmed offline-copy
cleanup when no account can open More.

## Privacy, platform, and public links

Sensitive previews, text, offline retention, and local handoff require explicit
reveal or confirmation. Thumbnails are memory-bounded. Extracted text, email
HTML, and sensitive previews do not enter persistent caches.

When inactive, Flutter removes live content from pointer and semantics trees and
adds a blurred tinted privacy surface. iOS adds a native material cover before
the app-switcher snapshot. Android 12+ blurs the window and tints Recents.
Android 8–11 uses `FLAG_SECURE`, which also disables screenshots and recording,
because the system may snapshot before pause callbacks.

The Runner and Share Extension embed `PrivacyInfo.xcprivacy`. Both declare disk
capacity checks for the free-space reserve; Runner also declares app-container
timestamp access. Android disclosures cover Google Play services ML Kit
diagnostics, usage analytics, identifiers, and pairing auto-zoom data. Suchi
operates no ads, crash-reporting service, or document relay.

Documents exposes a **Shared documents** scope backed by the server's
`share_link=active` filter. The server remains authoritative for ownership,
expiry, revocation, access, and trash filtering.

About displays the installed version, application license, dependency notices,
bundled font licenses, and one fixed external URL: `https://suchi.page/`. It
does not embed repository, privacy, security, support, or email destinations.
**Privacy & storage** owns the in-app privacy explanation.

## Verification

- `make check` runs formatting, static analysis, and Flutter tests.
- `make api-check SERVER_ROOT=/path/to/suchi` verifies mirrored fixtures and
  exercises client requests against the server revision in `tool/toolchain.json`.
- `make android` and `make ios` validate native integration builds.
- Tests live beside their feature under `test/`; native adapter tests cover path,
  link, depth, size, and manifest validation.
- Simulator and mock tests do not establish physical scanner, camera, picker,
  share, background scheduling, lifecycle, or signed-distribution behavior.
  Those gates require the device evidence listed in [RELEASE.md](RELEASE.md).
