<p align="center">
  <img src="assets/brand/suchi-mark.svg" alt="Suchi Companion" width="112">
</p>

<h1 align="center">Suchi Companion</h1>

<p align="center">
  <b>Capture on your phone. Keep it in your archive.</b>
</p>

<p align="center">
  <a href="https://apps.apple.com/us/app/suchi-companion/id6817310696">App Store</a> ·
  <a href="https://github.com/johnnybravo-xyz/suchi-companion/releases/latest">Android APK</a> ·
  <a href="https://github.com/johnnybravo-xyz/suchi">Suchi server</a> ·
  <a href="https://suchi.page/?#privacy">Privacy</a>
</p>

<p align="center">
  <img src=".github/readme/companion-screens.png" alt="Four Companion screens: Scan, the upload Queue, the Inbox of documents waiting to be filed, and Search results for warranty." width="860">
</p>

Suchi Companion is the iPhone and Android app for
[Suchi](https://github.com/johnnybravo-xyz/suchi), a self-hosted document
archive. Scan a sheet of paper or share a PDF from another app, and it goes
straight to your own Suchi server. Account-bound uploads continue through
OS-managed background work and otherwise remain queued until connectivity and
execution time are available.

There is no Suchi account and nothing in between: the app talks only to the
server you pair it with. You need a Suchi server reachable over HTTPS. The app
is free, with no ads and no in-app purchases.

- **Apple:** download the iPhone app from the [App Store](https://apps.apple.com/us/app/suchi-companion/id6817310696).
  Native iPad support is available on `main`, not in the `v0.5.0` release.
- **Android:** download the signed APK from
  [GitHub Releases](https://github.com/johnnybravo-xyz/suchi-companion/releases/latest).
  Android updates are manual; verify the published SHA-256 before installing.

## Capabilities

- Scan cleaned-up documents or retain the full camera frame as a photo PDF.
- Import PDF, JPEG, PNG and HEIC/HEIF files from system pickers and share sheets.
  On iOS, open Companion once after updating. **Upload queued** means iOS
  accepted the background request, not that the server received the file.
  Open Companion to upload sooner or if the share sheet says **Saved on this device**.
- In **More → Watched folders**, adding a folder saves it without scanning it.
  Turn on **Auto-import new files** to queue new arrivals without review.
  Use **Review existing files** to import files already there.
  Your phone decides when to check in the background. Companion also checks
  when you open it or return to it.
- Keep account-bound uploads in a protected, retryable background queue.
- Browse Inbox, Documents, Saved Views, Search and Trash; edit filing metadata.
  On iPhone and iPad, touch and hold a document to preview it or file it.
  Swipe a document left to remove its offline copy or move it to Trash.
  Sensitive previews remain concealed until you explicitly open them.
  Tap **Undo** within five seconds of filing or moving a document to Trash.
  After that, you can still restore deleted documents from **More → Trash**.
- Review workflow approvals and suggested document changes in **Inbox**.
  If more than 200 approvals are waiting, older ones appear as you review.
  Date suggestions are listed separately.
- Export a reviewed date as an all-day calendar event with an optional reminder.
- Save verified files for offline use, with progress, cancellation and stale-copy
  updates.
- Preview documents, protected email HTML and extracted text with sensitivity
  gates.
- Share a document link with an optional password, or share the original file.
- Use System, Light or Dark appearance and Standard, Compact or Detailed lists.
- Adapt navigation, document reading, settings and sheets to compact phones,
  iPad windows and iPhone Duo display divisions without losing browsing state.

Camera, picker, share, queue, temporary export and offline writes preserve a
512 MiB free-space reserve. Individual staged or downloaded files are limited
to 64 MiB. There is no separate aggregate app quota: retained files are bounded
by available device capacity and the reserve. Queue and offline files are stored
in device-protected, backup-excluded app storage.

## Language

Companion follows the language set for the app on your device. English is the
only language available so far. The app language is independent of the Suchi
web app, document languages and OCR settings.

## Pairing

Run a compatible Suchi server over HTTPS. In the web app, open **Settings →
Mobile app**, create a one-use pairing code, then choose **Scan QR code** or
**Paste pairing link** in Companion. Review the server address and device name
before confirming.
If you pair by password and Suchi asks for a second factor, enter an
authenticator code or a recovery code.

Release builds accept HTTPS origins only. Debug builds may use localhost or
private-LAN HTTP for development. Redirects never receive mobile credentials.

For a self-signed or private-CA server, use a Suchi version that supports
`MOBILE_PAIRING_CERT_SHA256`. Set it to `auto` for direct TLS or to the proxy
leaf certificate’s SHA-256 fingerprint (64 hex digits). Restart Suchi, then
scan or paste a fresh link from your own trusted web session. Check the
fingerprint against the server certificate before pairing. If the certificate
changes, background uploads stop and queued files stay on the device. Verify
the new certificate and pair again. Manual sign-in still requires a certificate
your device trusts.

The baseline API is verified against **Suchi v0.8.0**. The exact revision and API contract are pinned in
[`tool/toolchain.json`](tool/toolchain.json).

## Recurring Documents

Recurring Documents requires **Suchi v0.7.0** or later.

Search for one recurring bill, statement or payslip. Choose **Save as Saved
View → Track monthly gaps**, then select the year and date to use. **Issued**
uses accepted issue dates; **Document date** uses the document's creation date,
not its upload date. The tracker does not change which documents match the view.

In **Search → Recurring Documents**, each strip starts with the first saved
month and shows up to 12 months. Once more than 12 months have finished, it
shows the last 12 finished months in the saved range. Blue means a match.
Amber marks a finished month to check. Outlined months aren't due yet.
**Show all** expands the list above **Saved Views**.

Tap a tracker to open the checklist at the year of the first visible gap.
If counts are still loading or unavailable, the checklist opens at the current
year or the nearest year in the saved range. The strips refresh when a month
ends, including when you return to the app.
Use the year controls to check other months. Expand **Matched months** to open
files, or review **Unknown month** across all years before uploading another copy.
**Compare all** lines up the trackers by month. Choose a year and use
each tracker’s saved date setting or compare them on the same date basis.
Use the menu beside a tracker to open its documents or delete a view you own.

For a one-time check, search and tap the calendar next to **Language**.
This doesn’t create a tracker or use your device calendar.

Opening **Search** refreshes Saved Views and recurring trackers from the server.
If Search is already open, switch to another tab and back. A people icon marks
Views shared with you. You can open them and check recurring documents, but
only the owner can delete the View.

Tap a Saved View’s name to open its documents. Tap **×** at the top right or
swipe from the left edge on iOS to return to Search without changing your
Documents tab.

## Find, file and reprocess

Tap a search result, including its highlighted excerpt, to open the document.
Tap **Find in text** at the end of the excerpt to jump to the matching passage.
You can also filter by language without typing a query. Use the arrows in
detail to move between loaded results. Long-press a document to refile it.
With a keyboard, use **J/K** to move, **Enter** to open and **F** to file.

**Rescan document** queues another processing pass. If the archive offers
multiple OCR languages, choose languages for this run or leave all unchecked
to use the archive settings. Otherwise the rescan queues immediately.
Tap your initials to check your account and connection. **Filing tree** shows
the tree’s name, such as **Household**, when your server supplies it.

## Share a document

Open the document and tap **Share**. **Network** links work for anyone
with the link who can reach your Suchi server. If your server supports
**Public** links, you can instead create an internet-accessible link.
Public links expire after seven days by default. Use **Link options** to
change the expiry or add a password. Send the password separately.

## Add a document date to your calendar

Open an online document and tap **Calendar dates**. For a sensitive document,
choose **Reveal preview** first. You need permission to manage document dates.
Only accepted dates reviewed by a person and specifying an exact day can be
exported. Review pending dates in **Inbox → Approvals**.

Choose a date and a **Reminder**: none, on the day, or 1, 7, 30, 60 or 90 days
before. Due dates default to one day before, renewal and expiry dates to seven
days before, and other dates to no reminder. Tap **Share .ics** to save the
file or send it to a compatible app. Android also offers **Open .ics**. Check
the reminder after import: calendar apps handle alerts differently.

Companion creates one event locally with the document title, date role and a
link that still requires Suchi access. It includes no file attachment or quoted
text. Your calendar provider may keep a copy. Later changes in Suchi won’t
update the event.

## Privacy and Android ML Kit disclosure

Documents, account metadata, scoped pairing credentials and edits travel only
between the device and the server selected by the user. Suchi operates no ads,
crash-reporting or document-relay service. The app does not request broad photo
library or storage access; folder import reads only the folder you pick. Sensitive previews require confirmation, and
sign-out does not silently discard failed uploads or protected offline files.
See the deployed [privacy policy](https://suchi.page/privacy/) and the in-app
**More → Privacy & storage** and **More → About** surfaces.

On Android, the document and pairing QR scanners are Google Play services ML
Kit features. Google documents collection of device and app information,
identifiers, performance and configuration metrics, and feature event and
error data for diagnostics and usage analytics. Pairing QR auto-zoom
additionally collects a generated scanning-session ID, zoom changes and
predicted barcode bounding-box coordinates. For pairing QR scans, Google says
image processing occurs on-device and it does not store the image or result.
See Google's [ML Kit Android data
disclosure](https://developers.google.com/ml-kit/android-data-disclosure) and
[Google code scanner
guide](https://developers.google.com/ml-kit/vision/barcode-scanning/code-scanner).

## Development

Current source line: **v0.5.0**. The app uses package ID
`page.suchi.companion`; iOS also ships
`page.suchi.companion.ShareExtension` with App Group
`group.page.suchi.companion`.

Use the pinned Flutter, Dart, Android and Xcode versions in
[`tool/toolchain.json`](tool/toolchain.json):

```sh
flutter pub get
make check
make android
make ios
```

See [DEVELOPMENT.md](DEVELOPMENT.md) for setup,
[ARCHITECTURE.md](ARCHITECTURE.md) for app and native boundaries, and
[RELEASE.md](RELEASE.md) for mandatory release gates. Third-party components,
bundled fonts and their terms are recorded in [NOTICE](NOTICE) and exposed
under **More → About → Open-source licenses**. Report vulnerabilities through
the [Suchi security guidance](https://suchi.page/security/); never put tokens
or document data in public issues.

## License

Copyright (c) 2026 Ritesh Shrivastav. Suchi Companion is available under two
licenses:

- **[GNU Affero General Public License v3.0](LICENSE)** — free for everyone.
- **Commercial license** — for distributors who cannot accept the AGPL terms.
  Write to <contact@suchi.page>.

Suchi Companion follows the same licensing and contribution terms as
[Suchi](https://github.com/johnnybravo-xyz/suchi). Before we merge your first
contribution, please sign the [Contributor License Agreement](https://github.com/johnnybravo-xyz/suchi/blob/main/CLA.md#how-to-sign)
by adding your name to [Suchi’s contributor list](https://github.com/johnnybravo-xyz/suchi/blob/main/CONTRIBUTORS.md).
One signature covers both projects, including translations.
