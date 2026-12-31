# Privacy

When recording is enabled, Lenta stores supported clipboard contents, the source
application name, copy time and device name. History, favorites and collections
work without an account. Lenta has no built-in analytics or automatic reporting
of clipboard contents or crashes.

[Dictation](#optional-dictation) · [History filters](#clipboard-source-exclusions) · [Google Drive](#optional-google-drive-connection) · [Updates](#checking-for-updates)

## On your Mac

Lenta hides the history panel, Quick Search and preview when the display or
Mac sleeps or your session becomes inactive. It also hides them if it receives
a screen lock notification. This signal is not guaranteed on every lock.
An unfinished preview edit stays in memory for you to resume manually.
Hiding windows leaves clipboard recording settings unchanged.

The journal and local secrets are encrypted with AES-256-GCM in
`~/Library/Application Support/Lenta/Local`. The master key is stored locally with
0600 permissions in a 0700 directory. Lenta does not use iCloud or Keychain.
The app checks ownership and rejects symbolic links and hard-linked local keys.
Another program running with your user permissions can access both data and key.
Full-disk encryption remains an operating-system setting.

When an upgrade separates the journal and Drive keys, Lenta verifies a new
local journal before opening it. The original encrypted journal stays on the
Mac as a recovery copy of the pre-upgrade state. History deletion and
retention apply to the active journal.

Spotlight search is optional and disabled by default on each Mac. Choose the scope before enabling it. Lenta adds limited card text, titles, link text and enabled OCR results from
the selected scope to a protected Core Spotlight index on this Mac. Apple
manages that system index. Lenta omits file names used as fallback text for images and PDFs. Names in explicit titles and OCR results may still appear. The index does not sync through Lenta or iCloud.
macOS can show matches and use indexed content for system search experiences.
Before indexing recognized HTTP and HTTPS links, including those in prose,
titles and OCR passages, Lenta removes the username, password, query and
fragment. The saved card retains the full URL. Hosts, paths, unrecognized
links and surrounding text may still contain sensitive information.
Your macOS search settings govern online suggestions and search requests.
Removing a card, changing scope or turning off the integration queues
the corresponding index cleanup. Settings and backups do not transfer the
Spotlight permission to another device.

Frequently pasted uses encrypted local counters for up to 256 card IDs in
order of use. These counters contain no clipboard text, timestamps or target
app names. They do not sync. Right-click the section to reset the counts.
Quick Preview search, syntax highlighting and link cleanup run on your Mac.
Lenta does not open links to remove tracking parameters. Contact and address
recognition runs locally. Choosing an action hands the email address to your
mail app, the confirmed number to your calling app, or the street address to
the Maps service. Lenta does not send a message on your behalf.
Template values are used for that paste only. The resulting text goes to
the clipboard and the destination app. Other clipboard tools can read it.

You can pause recording, exclude apps, set retention or clear history. Automatic
retention preserves favorites, pinned cards and cards in regular collections. Deletion does not promise
forensic erasure from SSDs, other applications or existing backup archives.

Manual deletion from the shelf keeps an encrypted recovery copy in local Trash
for seven days. Lenta checks expiry at launch and during maintenance while running.
Trash stays out of Drive and Lenta archives. Other Macs receive the deletion.
Automatic cleanup, permanent deletion and temporary in-memory history bypass Trash.
When excluding a source app, you can separately opt to permanently delete
the selected card. Other cards from that app remain in the history.
Restoring an item creates a new history entry and it can sync again.

Saved searches include the query text, source and filters in the encrypted collection
catalog. Titles, pins, smart collections and delivery references follow history sync
even when shared settings are off. Sending a card marks it for a specific inbox.
Every Mac sharing the history still has access to that card. Each sender retains
up to 50 references. Inbox dismissal is local. Template expansion with clipboard
text requires confirmation. It overwrites the system clipboard and marks the result
as transient. Other programs may still read it.

## Clipboard source exclusions

New profiles have no preselected apps. Upgrading preserves saved exclusions. Add any app that handles sensitive text
under **Settings → Privacy**. Clipboard markers for concealed and temporary
content still apply. Under **Settings → Privacy → History recording**, **Skip recognized keys
and tokens** is on by default. Lenta checks copied text and URLs locally.
In 0.5.58 it also checks dictated text before saving it to history.
A match skips the entire history entry. The filter leaves text entry,
manual copying and pasting unchanged. One-time codes, ordinary passwords
and text in images can still enter history.

macOS does not provide an authenticated writer identity for each pasteboard change. The frontmost application at polling time is not necessarily the application that copied the data. When the exclusion list is nonempty, Lenta checks the foreground bundle identifier across consecutive polls and observes application activations. It skips a change if the source is excluded, unknown, or not stable across the interval, including a switch away and back observed between polls. Skipped changes are not retried when focus changes. This can also skip legitimate copies, for example immediately after switching applications or before the first baseline poll.

Background writers, helpers and delayed or missed activation notifications can cause incorrect attribution. Pause recording before copying sensitive data if you need to avoid capture. An empty exclusion list does not require a stable foreground application. Lenta checks the clipboard generation even with an empty list and drops the entire capture if the clipboard changes while it is being read. macOS independently controls background clipboard reading. If reading is denied, Lenta skips clipboard changes and displays the permission status.

On macOS 27.3 and later, automatic paste and app-specific mouse control use separate capability checks. You can choose individual apps or open macOS settings to grant access to all apps. If a target is unavailable or the system rejects the action, the card is available for manual paste and native scrolling remains available. System permissions are managed per Mac and are not synchronized.

## Checking for updates

Both the release ZIP and the default source build check
[GitHub Releases](https://github.com/tsenilov/lenta/releases) on launch and every six hours.
Opening **Settings → Updates** can trigger a fresh check after five minutes.
Turn off **Check automatically** there to limit checks to manual requests.

Lenta requests the latest public release metadata and, for a newer version,
the signed update feed. Choosing **Update** downloads the archive. GitHub and its
download hosts can see your IP address, request headers, timing and requested
files. Lenta sends no clipboard contents, Google credentials or GitHub token
with these requests. Sparkle system profile reporting is disabled.

## Optional Google Drive connection

The official release includes a Google OAuth desktop app configuration.
The source repository contains no client configuration or user tokens.
To enable sync, choose [Sign in with Google](docs/USER-GUIDE.md#10-connect-google-drive-and-another-mac)
in Settings → Sync and authorize access in your browser. Google handles account
authentication. The app stores the resulting access and refresh tokens in its
encrypted local secrets store. Existing connections with valid authorization
continue working after an update.

| Action | What leaves your Mac |
|---|---|
| Connect Google | Browser sign-in, an authorization code and token exchange with Google. Drive requests use the access token. Refresh tokens go to Google’s token endpoint |
| Sync with Drive | Encrypted clipboard records and collection metadata. Standard sync stores the keys for those records in Lenta’s private application storage. Protected sync sends public identities and wrapped keys. Device names, sizes and timing remain visible to Google |
| Share settings across Macs | Encrypted preferences including app exclusions, shortcuts, appearance and wheel tuning. Drive can see opaque device identifiers, revision numbers, file sizes and timing |
| Back up settings | Encrypted preferences including device name, exclusions, shortcuts and manual order. The Drive description may identify the device. Clipboard payloads, OAuth tokens and keys are excluded |
| Full archive | A separately password-protected archive, uploaded to Drive only by choice |

Drive stays disconnected until you sign in. Standard sync uses the app’s
hidden storage. Google authorization that grants access to this storage also
gives access to the sync keys. Device registrations include a local device
identifier, name and last exchange date.
Disconnecting a device adds a stop record for participating clients. Existing
copies on that Mac remain there. In protected groups, only approved peers get
wrapped keys. Existing manually selected folders use their separately granted
access. [Trust boundaries](SECURITY.md#trust-boundaries)

Shared settings are on by default when you connect Drive. To customize a Mac
independently, turn off **Settings → Sync → Sync settings**
before connecting or at any later time. Existing copies stay on Drive. Each Mac
keeps up to two recent profile revisions after successful cleanup. Each revision
also contains the preceding shared settings for merging concurrent edits.
The local login item, recording state, permissions, history retention and backup
schedules stay outside this profile. Clipboard exclusions are combined on joining.

Daily settings backup is opt-in. An explicit previous choice is preserved.
Outside protected groups, Lenta keeps up to seven encrypted settings backups
per Mac after cleanup. Protected Drive backups are not deleted automatically.
Local export uses a separately password-protected settings file. Older JSON
backups remain readable. New full archives omit the payloads and titles of
deleted cards and retain deletion markers.
After a switch from protected to standard sync, Lenta keeps an encrypted local
list of card IDs selected for standard Drive archives. It contains no card text
or titles. The list is scoped to the account, device and conversion. It lets
later archives include deletion markers for those cards without including the
earlier protected history. Older archives may lack these markers.
When a different Mac deletes one of those cards, the encrypted archive
manifest records the card ID. It omits the other Mac’s operation log. Copies
with this additional field require Lenta 0.5.64 or later to restore.

## Previews and file transfers

External image links inside HTML are not downloaded automatically. Lenta copies
image and PDF data directly. When you drag an image or PDF or copy a card
captured as a file, the receiving app can request a file URL. Lenta then creates
a plaintext temporary file with 0600 permissions in a 0700 directory. Cleanup
is scheduled after about ten minutes. The receiving app may keep a separate copy.

## Text recognition and shared materials

On-demand system text selection is available in image previews. Optional
background OCR search is disabled by default. Its index
stays local and encrypted, can be cleared separately, and is not synchronized.
Removing a card invalidates its recognized text even when OCR is off. Lenta
reconciles this index with the journal on successful open.

Remove personal card contents, device names and paths before sharing screenshots
or diagnostic logs. Error messages should expose allowlisted technical codes,
not raw Google response bodies that may include file or account identifiers.

[Security model](SECURITY.md) · [Русское описание проекта](README.ru.md).

## Optional dictation

[Dictation](docs/USER-GUIDE.md#dictation) stays off until you enable it on this Mac. Enabling it or selecting a
new language while enabled may contact raw.githubusercontent.com to download
the chosen model and the voice detector. The server sees a normal HTTPS
request including your IP address and the requested model file. Lenta verifies
file sizes and SHA-256 digests and caches the files locally. The operating
system can clear this cache.

Lenta requests microphone access on first use. Each recording lasts up to
10 minutes. A rolling buffer holds up to 10 seconds of microphone samples.
Audio is processed in memory on this Mac and is never uploaded by
Lenta. Draft words can appear in the destination field while you speak.
The receiving app may save or sync them before you finish. Press Esc or the dictation key again to finish
recording and keep the result. Pausing history alone does not stop dictation.

Direct insertion uses Accessibility to check the original field, selection
and inserted text. This can involve reading the field’s contents locally.
For supported web editors, Lenta can send text input directly to the app.
It does not press Return or change the clipboard. The destination app can
save or sync the text independently.

If focus moves, Lenta stops writing to the original field. Words already
entered can remain there. When Lenta detects that another app has become
active, it stops recording, finishes recognition and skips further insertion.
Moving between fields in the same app does not by itself stop the microphone.
When Lenta detects secure input, it cancels dictation
and discards the pending history entry. Otherwise, if focus moves or insertion
can’t be confirmed, the final text can still appear in Lenta history.

Lenta can store the final text, original app, time and device as a history card.
History must stay enabled throughout the recording and recognition.
Pausing history, changing the app exclusion list or changing the
[key and token filter](#clipboard-source-exclusions) cancels the pending
entry, even if you undo that change before dictation ends. The original
app’s exclusion, duplicate settings and protected input restrictions apply.
Saved text follows your history sync, backup and Spotlight settings.
Dictation preferences and microphone permission stay local to each Mac.
