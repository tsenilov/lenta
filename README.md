<p align="center"><a href="https://tsenilov.github.io/lenta/"><img src="Sources/Lenta/Resources/LentaRibbon.png" width="72" alt=""></a></p>
<h1 align="center">Lenta</h1>
<p align="center"><strong>Searchable clipboard history</strong><br>Find and paste text, links, images and PDFs you copied earlier. Works offline without an account.</p>

<p align="center"><a href="https://github.com/tsenilov/lenta/releases/latest"><strong>Download for Mac</strong></a> · <a href="#install">Install</a> · <a href="https://tsenilov.github.io/lenta/">Website</a> · <a href="docs/USER-GUIDE.md">User guide</a> · <a href="README.ru.md" lang="ru">Русский</a></p>

<p align="center">Free · macOS 14+ · Apple Silicon &amp; Intel · <a href="https://github.com/tsenilov/lenta/releases/tag/v0.5.35">0.5.35</a> · <a href="LICENSE">GPLv3</a></p>

[![Lenta in action. Search for a link, filter train tickets and switch to dark mode](docs/media/en/porto.webp)](https://tsenilov.github.io/lenta/#demo)

<p align="center"><a href="https://tsenilov.github.io/lenta/#demo">Watch the demo · 20s</a>　·　<a href="docs/media/en/lenta-screencast.mp4">Full tour · 67s</a>　·　<a href="docs/MEDIA.md">Screenshots</a></p>

## Install

> Using 0.5.34 or earlier? Download the [new release](https://github.com/tsenilov/lenta/releases/latest) once, quit Lenta and replace the app in Applications. Keep your data folder. Future updates are available in Settings.

1. Download the ZIP and `SHA256SUMS` from the [same release](https://github.com/tsenilov/lenta/releases/latest). In Terminal, run `shasum -a 256 -c SHA256SUMS` in the folder containing both. Only continue if the ZIP passes with `OK`.
2. Unzip the app, move `Lenta.app` to Applications, open it and choose **Start recording**.
3. Allow Accessibility for automatic paste. Without it, press <kbd>⌘V</kbd> after selecting a card.

> [!IMPORTANT]
> **First launch.** The app has no Apple Developer ID signature or notarization. If macOS cannot verify the developer, check the download and decide whether you trust its source. After trying to open Lenta, use **System Settings → Privacy &amp; Security → Open Anyway** for Lenta if offered. Stop if macOS reports malware or damage. [Apple’s guide](https://support.apple.com/en-us/102445).

Use **Settings → Updates** for subsequent releases. Sparkle verifies the update signature. No GitHub account is required.

## Quick start

Copied over a link you still need? Press <kbd>⌃⌘V</kbd>, type part of the address and press <kbd>Return</kbd> to paste it.

| Action | Default shortcut |
| --- | --- |
| Open Lenta | <kbd>⌃</kbd> <kbd>⌘</kbd> <kbd>V</kbd> |
| Select a card | <kbd>←</kbd> <kbd>→</kbd> |
| Preview the whole item | <kbd>Space</kbd> |
| Paste the selection | <kbd>Return</kbd> |
| Paste one of the first nine cards | <kbd>⌘</kbd> <kbd>1–9</kbd> |

## Smart collections

Create a smart collection called “Tickets” with the keyword “Ticket”. Lenta gathers matching clips from your history and adds new ones as you copy them. Search for “Porto” within the collection to find tickets for that city.

[![Three train tickets in a smart collection](docs/media/en/porto-tickets.png)](docs/media/en/porto-tickets.png)

To keep a clip beyond automatic cleanup, pin it, mark it as a favorite or move it to a regular collection.

[Light mode](docs/media/en/porto-history.png) · [Dark mode](docs/media/en/porto-dark.png) · [Themes](docs/media/en/themes.png) · [Settings](docs/media/en/settings.png) · [Sync](docs/media/en/sync.png)

## Privacy and sync

- **On this Mac.** Lenta encrypts your history and stores it locally. Pause recording from the menu bar at any time.
- **App exclusions.** No apps are excluded by default. Passwords copied as plain text can enter history. Choose apps to exclude in **Settings → Privacy**.
- **Across Macs.** [Google Drive sync](docs/USER-GUIDE.md#10-connect-google-drive-and-another-mac) is optional. Lenta encrypts history before uploading it. To customize each Mac independently, turn off shared settings before signing in.

## Resources

[Privacy](PRIVACY.md) · [Build from source](CONTRIBUTING.md#build-and-test) · [Languages](docs/LOCALIZATION.md)

[Release notes](docs/RELEASE-NOTES.md) · [Security](SECURITY.md) · [Contributing](CONTRIBUTING.md) · [License](LICENSE) · [Third-party notices](THIRD-PARTY.md)

---

<p align="center"><strong>English</strong> · <a href="README.ru.md">Русский</a> · <a href="docs/i18n/de.md">Deutsch</a> · <a href="docs/i18n/fr.md">Français</a> · <a href="docs/i18n/es.md">Español</a> · <a href="docs/i18n/it.md">Italiano</a> · <a href="docs/i18n/pt-BR.md">Português (Brasil)</a> · <a href="docs/i18n/ja.md">日本語</a> · <a href="docs/i18n/ko.md">한국어</a> · <a href="docs/i18n/zh-Hans.md">简体中文</a> · <a href="docs/i18n/pl.md">Polski</a> · <a href="docs/i18n/nl.md">Nederlands</a> · <a href="docs/i18n/zh-Hant.md">繁體中文</a> · <a href="docs/i18n/tr.md">Türkçe</a> · <a href="docs/i18n/id.md">Bahasa Indonesia</a> · <a href="docs/i18n/vi.md">Tiếng Việt</a> · <a href="docs/i18n/hi.md">हिन्दी</a> · <a href="docs/i18n/cs.md">Čeština</a> · <a href="docs/i18n/sv.md">Svenska</a> · <a href="docs/i18n/da.md">Dansk</a> · <a href="docs/i18n/nb.md">Norsk (bokmål)</a> · <a href="docs/i18n/kk.md">Қазақша</a></p>
