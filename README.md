<p align="center"><a href="https://tsenilov.github.io/lenta-macos/"><img src="Sources/Lenta/Resources/LentaRibbon.png" width="72" alt=""></a></p>
<h1 align="center">Lenta</h1>
<p align="center"><strong>Clipboard history for Mac</strong><br>Find text, links, images and PDFs you copied earlier. No account required.</p>

<p align="center"><a href="https://github.com/tsenilov/lenta-macos/releases/latest"><strong>Download for Mac</strong></a>　·　<a href="#install">Install</a>　·　<a href="https://tsenilov.github.io/lenta-macos/">Website</a>　·　<a href="docs/USER-GUIDE.md">User guide</a></p>

[![Lenta in action. Search for a link, filter train tickets and switch to dark mode](docs/media/en/porto.gif)](https://tsenilov.github.io/lenta-macos/#demo)

<p align="center"><a href="https://tsenilov.github.io/lenta-macos/#demo">Watch the demo · 20s</a>　·　<a href="docs/media/en/lenta-screencast.mp4">Full tour · 67s</a>　·　<a href="docs/MEDIA.md">Screenshots</a></p>

<p align="center">macOS 14+ · Apple Silicon &amp; Intel · <a href="https://github.com/tsenilov/lenta-macos/releases/tag/v0.5.34">0.5.34</a> · GPLv3</p>

<p align="center"><strong>English</strong> · <a href="README.ru.md">Русский</a> · <a href="docs/i18n/de.md">Deutsch</a> · <a href="docs/i18n/fr.md">Français</a> · <a href="docs/i18n/es.md">Español</a> · <a href="docs/i18n/it.md">Italiano</a> · <a href="docs/i18n/pt-BR.md">Português (Brasil)</a> · <a href="docs/i18n/ja.md">日本語</a> · <a href="docs/i18n/ko.md">한국어</a> · <a href="docs/i18n/zh-Hans.md">简体中文</a> · <a href="docs/i18n/pl.md">Polski</a> · <a href="docs/i18n/nl.md">Nederlands</a> · <a href="docs/i18n/zh-Hant.md">繁體中文</a> · <a href="docs/i18n/tr.md">Türkçe</a> · <a href="docs/i18n/id.md">Bahasa Indonesia</a> · <a href="docs/i18n/vi.md">Tiếng Việt</a> · <a href="docs/i18n/hi.md">हिन्दी</a> · <a href="docs/i18n/cs.md">Čeština</a> · <a href="docs/i18n/sv.md">Svenska</a> · <a href="docs/i18n/da.md">Dansk</a> · <a href="docs/i18n/nb.md">Norsk (bokmål)</a> · <a href="docs/i18n/kk.md">Қазақша</a></p>

## Quick start

Copied over a link? Open Lenta, type part of the address and paste the matching card.

| Action | Default shortcut |
| --- | --- |
| Open Lenta | <kbd>⌃</kbd> <kbd>⌘</kbd> <kbd>V</kbd> |
| Select a card | <kbd>←</kbd> <kbd>→</kbd> |
| Preview the whole item | <kbd>Space</kbd> |
| Paste the selection | <kbd>Return</kbd> |
| Paste one of the first nine cards | <kbd>⌘</kbd> <kbd>1–9</kbd> |

## Install

1. Download the ZIP and `SHA256SUMS` from the [same release](https://github.com/tsenilov/lenta-macos/releases/latest). Run `shasum -a 256 -c SHA256SUMS` in the folder containing both. Only continue if the ZIP passes with `OK`.
2. Unzip the app, move `Lenta.app` to Applications, open it and choose **Start recording**.
3. Allow Accessibility for automatic paste. Without it, press <kbd>⌘V</kbd> after selecting a card.

> **First launch.** The app has no Apple Developer ID signature or notarization. If macOS cannot verify the developer, check the download and decide whether you trust its source. After trying to open Lenta, use **System Settings → Privacy &amp; Security → Open Anyway** for Lenta if offered. Stop if macOS reports malware or damage. [Apple’s guide](https://support.apple.com/en-us/102445).

Use **Settings → Updates** for subsequent releases. Sparkle verifies the update signature. No GitHub account is required.

## Smart collections

Create a collection called “Tickets” with the word “Ticket”. Matching clips appear as you copy them. Type “Porto” within the collection to find the tickets for that city.

[![Three train tickets in a smart collection](docs/media/en/porto-tickets.png)](docs/media/en/porto-tickets.png)

To keep a clip beyond automatic cleanup, pin it, mark it as a favorite or move it to a regular collection.

[Light mode](docs/media/en/porto-history.png) · [Dark mode](docs/media/en/porto-dark.png) · [Themes](docs/media/en/themes.png) · [Settings](docs/media/en/settings.png) · [Sync](docs/media/en/sync.png)

## Privacy and sync

- History is encrypted on your Mac. Pause recording at any time. You can turn off launch at login in General settings.
- Exclusions start empty. A password copied as plain text can enter history. Choose apps to exclude in **Settings → Privacy**.
- [Google Drive sync](docs/USER-GUIDE.md#10-connect-google-drive-and-another-mac) is optional. Turn off shared settings before signing in to customize a Mac independently. Key exchange is automatic in the default hidden folder. For a manually selected folder, update both Macs and compare their pairing codes.

[Privacy](PRIVACY.md) · [Build from source](CONTRIBUTING.md#build-and-test) · [Languages](docs/LOCALIZATION.md)

[Release notes](docs/RELEASE-NOTES.md) · [Security](SECURITY.md) · [Contributing](CONTRIBUTING.md) · [License](LICENSE) · [Third-party notices](THIRD-PARTY.md)
