# Changelog

## Unreleased

- Recurring trackers follow the saved months instead of starting over in
  January. Tap a tracker to check the year of the first visible gap.
  Before the summary loads, the tracker opens the current year within its
  saved range. Missing months refresh when the month changes.

- Tap anywhere on a search result to open the document, including the highlighted
  excerpt. Use **Find in text** to jump to the matching passage instead.

- Pair with a private HTTPS server by scanning or pasting a pairing link
  that includes its certificate fingerprint. Verify it before pairing.
  A new server certificate requires a new pairing.
  Background uploads stop retrying when the certificate no longer matches.

- Companion now uses the device’s app language for its interface and native
  prompts. English is the first supported language and the fallback.

- On iPad, read documents beside the list, touch and hold for a protected
  preview, and keep your place when resizing the window.

## 0.5.0 (2026-12-22)

- On iPhone, touch and hold a document for a protected preview.
  Open it or choose **File under…** without losing the existing filing shortcut.
- Swipe a document left for orange **Remove offline** and red **Trash** actions.
  A full swipe still removes only the confirmed offline copy.
- Undo now floats above the dock after filing or moving a document to Trash.
  It disappears after five seconds, or 15 seconds with a screen reader.
- Sharing to Suchi on iOS now requests a background upload without waiting
  for you to reopen Companion. The share sheet tells you if you need to open
  the app instead.
- Files shared while Companion is offline stay queued for the paired account
  instead of asking you to choose an account again.
- Camera scans keep uploading while the app is visible when iOS asks Suchi
  Companion to free memory.
- Search refreshes Saved Views and recurring trackers when you open it,
  including those shared with you.
- Fix a blank screen after sign-in on iPhones where iOS reports the status
  bar as a full-width reserved area.
- Fix link creation. Links use **Network** by default. When the server
  supports **Public**, you can choose an expiring internet link instead.
- Password pairing now accepts authenticator and recovery codes.
- Inbox counts open approvals beyond the first 200. See how many are
  shown in **Approvals**. Older items appear as you review.
- Show all pages of pending date reviews. Outdated suggestions can be
  dismissed but not applied. Show the workflow name when its prompt is empty.
- Open documents dated before 1970 and flag unsupported Saved View filters
  instead of silently showing extra documents.
- Respect Suchi’s folder count and name limits, and confirm restores before
  showing success.
- The **Search** tab now shows a document with a magnifying glass.
- **Search → Recurring Documents** shows a year of matches and gaps on each
  tracker. Choose **Show all** for the full list, tap one for its checklist
  or **Compare all** to see monthly counts. You can also check a search once
  without saving it. Requires Suchi v0.7.0 or later.
- Saved View titles line up with the document list. Tap **×** at the top right
  or swipe from the left edge on iOS to return to Search without losing your
  place in Documents. Monthly checks now distinguish a refused request from
  a missing view.
- Account details, Appearance, Camera mode and other short sheets fit their
  contents again.
- Date, reminder and link expiry menus now line up with their fields
  instead of stretching to the edges of the screen.
- Filter by language, jump from highlighted excerpts into searchable document
  text and move between loaded documents without losing your place.
- Refile from Documents and undo filing just above the navigation dock.
  Saved Views respect versions and date-added sorting. Tags use display names
  when available, and rows skip missing thumbnails.
- See when uploads are being read, classified or paused. Rescans queue in
  one tap unless there are multiple OCR languages to choose from.
- Tap your initials to see your account, connection and filing tree name
  when available. Sign-out warns when the server could not confirm revocation.
- Open **Calendar dates** on a document to export one reviewed day as an
  all-day `.ics` event. Choose a reminder or leave it off. No calendar account
  or device calendar permission is needed.
- **More → Watched folders** saves each folder without scanning it. Turn on
  **Auto-import new files** to start watching, then review existing files
  separately. Checks run when you open or return to Companion and when your
  phone allows background work. Files in the archive or Trash are skipped. Requires
  Suchi v0.7.0 or later with the folder import profile.
- Folder names and scan times appear in the web app's **Watched folders** list.
  Signing out, or disconnecting the app on the web, forgets them.
- iPhone Duo layouts now consume iOS 27.1+ reserved regions and system edge
  placement, keeping document panes and controls outside display divisions and
  occlusions.
- User-started iOS uploads can continue without reopening the app when iOS
  grants background execution. Queuing multiple files shares one background
  transfer and avoids a crash when an upload starts on iOS 27.

## 0.3.0 (2026-11-20)

- Queued documents now upload through OS-managed background work on Android
  and iOS while remaining account-bound and retryable across interruptions.
- Document details show uploads made with this app as **Suchi Companion ·
  name**, using the server's `sources[].client`. Older servers keep the
  previous label.
- Builds now use Flutter 3.47.9 and Dart 3.13.7, including the upstream TLS
  trust-store security fix.
- Android releases are distributed as signed APKs through GitHub Releases with
  published checksums; installation and updates are manual.

## 0.2.0 (2026-10-09)

### Documents and review

- Create public document links with optional expiry and password protection,
  view active links under **Shared documents**, and preserve original-file
  sharing.
- Review every account-bound workflow approval plus title, filing-category,
  tag, correspondent, language, custom-field, and important-date suggestions
  from Inbox. Cards keep secondary context collapsed and submit the server's
  exact action choices.
- Use document titles for exported viewer filenames.

## 0.1.0 (2026-10-07)

Suchi Companion's first release brings secure mobile capture, upload, archive
browsing, and offline access to self-hosted Suchi accounts.

### Capture and upload

- Scan multi-page documents with the native Android and iOS document scanners,
  or capture a full-frame photo and convert it to a one-page PDF.
- Import PDFs and images from Files, Photos, Android sharing, and the iOS Share
  Extension into protected, account-bound staging.
- Track queued, uploading, processing, failed, and completed work across the
  app, with explicit retry, reassignment, and discard controls.
- Preserve unresolved files across restarts, connectivity loss, and account
  transitions without silently uploading them to another account.

### Documents

- Browse Inbox, document categories, Saved Views, Search, and Trash with
  Standard, Compact, or Detailed rows and configurable sorting.
- Open and share full documents under their current title, read extracted text,
  preview email bodies in a sandboxed WebView, and edit titles, filing,
  language, sensitivity, and tags.
- Create public Suchi links with optional expiry and password protection from
  document detail, keep original-file sharing available, and browse documents
  with active links under **Shared documents**.
- Review pending title, filing-category, tag, and important-date changes from a
  manila card above the Inbox list. Review cards keep changes compact, group
  supporting files under plain-language details, open the reviewed document
  directly, and provide account-bound Accept and Dismiss actions.
- Swipe right on an online Documents row to save or update its offline copy;
  swipe left on a saved row to open confirmed local removal.
- Browse saved copies in **Offline documents**. A full left swipe opens removal
  confirmation, while a partial left swipe keeps a tappable Remove action.
- Keep offline files in protected, backup-excluded, account-scoped storage with
  atomic writes, restart verification, a 64 MiB per-file limit, and a 512 MiB
  free-space reserve.

### Pairing and offline use

- Pair by single-use QR/link, password, or scoped token after confirming the
  server origin and negotiating the `suchi-companion-v1` contract.
- Require HTTPS outside debug-only local development and never send credentials
  across redirects or to external URLs.
- Continue using Documents, Scan, and More with a verified account during a
  network outage; uploads resume only after authenticated recovery.
- Quarantine offline copies during sign-out and restore them if credential
  deletion fails, avoiding partial or falsely successful sign-out.

### Privacy and accessibility

- Require explicit reveal before showing or retaining sensitive document
  content, and clear transient content on backgrounding or identity changes.
- Protect the app switcher and accessibility tree while the app is inactive.
- Explain device-local storage in **Privacy & storage**, including account and
  device totals plus explicit cleanup controls.
- Meet WCAG AA contrast for semantic text and controls, support large text and
  reduced motion, and keep primary touch targets at least 48 logical pixels.
- Include Android ML Kit disclosures and the required iOS privacy manifests.

### App and platform

- Ship as **Suchi Companion** with application ID `page.suchi.companion`, the
  four-strike Companion icon, light/dark/system appearance, and iPhone-only iOS
  distribution.
- Target Android API 36 with API 31 as the minimum; require iOS 26.0.
- Keep **About** limited to the installed version, license notices, and the
  stable `https://suchi.page/` root.
- Pin the exact compatible Suchi server revision and mirrored API fixtures used
  to verify this build.

### Release verification

- Run formatting, static analysis, Flutter tests, API fixture checks, Android
  lint/build checks, isolated iOS builds, and secret-canary checks in CI.
- Retain physical-device gates for scanner, camera, picker/share imports,
  cancellation, backgrounding, queue recovery, and account transitions before
  store submission.
