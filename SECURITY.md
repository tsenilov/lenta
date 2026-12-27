# Security

## Report a vulnerability

[Report a vulnerability privately on GitHub](https://github.com/tsenilov/lenta/security/advisories/new)

Sign in to GitHub and include the Lenta version, macOS version, steps to
reproduce the problem and its impact. Use synthetic data. Keep real clipboard
contents, archives, OAuth credentials and signing keys out of the report.
Please avoid public issues for security reports.

[Сообщить об уязвимости приватно](https://github.com/tsenilov/lenta/security/advisories/new)

Войдите в GitHub, укажите версии Ленты и macOS, опишите шаги воспроизведения
и возможные последствия. Используйте вымышленные примеры. Не прикладывайте
историю буфера, архивы, токены или ключи. Для уязвимостей используйте
приватную форму вместо публичных задач.

## Installation and updates

Use the [project releases](https://github.com/tsenilov/lenta/releases) or
[build from reviewed source](CONTRIBUTING.md#build-and-test).
For a manual download, check the ZIP against `SHA256SUMS` from the same
release. This detects a damaged or mismatched download. Both files come
from the same source, so the checksum alone cannot authenticate the publisher.

By default, the app checks public GitHub Releases without a token.
The app authenticates the update feed with the embedded
[Ed25519 public key](Config/update-public-key.txt) before displaying release
information. Sparkle checks the same signed feed, requires the Lenta bundle
identifier and verifies the archive before extraction. Both the version and the
build number must advance. Local builds use an ad hoc code signature by default.
First installation relies on the distribution channel you trust. Keep macOS
protections enabled and independently verify the source of a manual download.

Release maintainers prepare the feed after the draft ZIP has a GitHub asset ID.
On the signing Mac, sign the exact XML using the pinned Sparkle `sign_update`
tool and verify it with `scripts/prepare-update-feed.py` before making the draft
public. Keep the signing key in the restricted signing environment and keep a
separate recoverable copy. If the key is lost or compromised, suspend publication,
revoke exposed publication credentials and communicate recovery through an
independently verified channel. Existing installations require a manually
verified build to establish trust in a replacement key under this ad hoc model.

The official signed app includes its Google OAuth Desktop app configuration
at packaging time. Client configuration and account tokens are kept out of the
source repository. Google sign-in uses the system browser and the OAuth
authorization-code flow with PKCE and a state check on the local callback.
Account tokens are stored in the encrypted local secrets store. A source build
without a configured client offers the official release for Google sign-in.
Review the [privacy guide](PRIVACY.md) for local storage and Drive sync.

## Trust boundaries

- The local journal uses AES-256-GCM. The key is stored in the same user's private
  directory. This does not defend against malware running with that user's rights
  or a compromised operating system.
- The active journal uses a key separate from the seed used for Drive. On
  upgrade, Lenta verifies the journal under a new local key before switching
  to it. The original encrypted journal remains on the Mac for recovery.
  The existing cloud seed continues to read and write the current Drive data.
- Ordinary sync stores encrypted records and separate sync keys in Lenta’s
  private Google Drive application data. A Google authorization that can open
  that storage can read the ordinary sync keys. Local journal keys and protected
  group keys stay in their respective stores. A stop record tells cooperating
  Lenta clients to stop after their next registry check. Revoke authorization
  through Google to remove independent Google access.
- Protected enrollment uses short-lived, signed requests and responses with
  explicit visual confirmation. Existing group trust remains pairwise. Switching
  a protected Mac back to ordinary sync requires local consent. Subsequent
  records on that Mac use ordinary storage. The existing protected journal and
  peer state remain available for use in protected mode.
- In legacy mode, Google Drive receives encrypted clipboard payloads. In both hidden and selected
  folders, approve only matching device codes on both Macs. Approvals are local
  to the account, storage location and this Mac’s pairing key. Previously observed
  devices are not automatically approved. Upgrade all clients before sharing.
  The current protocol still lacks a signed roster and rollback protection.
  An older client can still enroll peers automatically. Previously distributed
  keys cannot be withdrawn by changing a permission.
- Hiding a Mac in the sidebar does not revoke the keys or data it already has.
  In a protected Drive group, each Mac confirms when it has stopped sending to
  the removed device. An offline peer may still be pending. Confirmation covers
  the checked participants and cannot erase previously received data.
- Once this Mac joins a protected group, it stops writing through the legacy
  Drive path. Legacy history remains local. The group publishes new operations
  authored by this Mac, and protects archive uploads using the same peer rules.
- Separate Google-account profiles are not implemented. A different account is
  blocked before the bound clipboard archive can be sent to it.
- Deletion does not erase copies in other apps, old backups, SSD snapshots or
  devices that have not synchronized. New archives retain deletion markers
  and omit deleted payloads. Version 2 settings backups require authenticated
  encryption bound to the file name. Import old JSON only from trusted sources.
- Explicit image/file drags can materialize plaintext in a private temporary
  directory for about ten minutes. The receiving app may retain its own copy.

Do not disable Gatekeeper, SIP or other macOS security protections to run tests.
Use an isolated temporary data directory and synthetic clipboard content.
