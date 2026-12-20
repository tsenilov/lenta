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
When you choose **Update**, Sparkle verifies the downloaded archive against
the [Ed25519 public key](Config/update-public-key.txt) included in Lenta.
This verification applies to in-app updates. It provides no assurance of
an Apple Developer ID signature or Apple notarization. Local builds use an
ad hoc code signature by default. Keep macOS protections enabled. Stop if
signature verification fails.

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
- Google Drive receives encrypted clipboard payloads. Automatic device enrollment
  in the default hidden folder trusts the account's roster. A malicious roster
  service could undermine enrollment. For a manually selected folder, approve
  only matching device codes on both Macs. Upgrade all clients before sharing.
  An older client can still enroll peers automatically. Previously distributed
  keys cannot be withdrawn by changing a permission.
- Hiding a Mac in the sidebar does not revoke the keys or data it already has.
  Cryptographic revocation needs key rotation and support from every participant.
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
