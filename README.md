<p align="center"><img src="Sources/Lenta/Resources/LentaRibbon.png" width="82" alt=""></p>
<h1 align="center">Lenta</h1>
<p align="center"><strong>Clipboard history for macOS 14 and later</strong><br>0.5.32 · build 52 · GPLv3</p>

<p align="center"><a href="https://github.com/tsenilov/lenta-macos/releases/download/v0.5.32/Lenta-0.5.32-macOS.zip"><strong>Download Lenta for macOS</strong></a> · <a href="#install">Install</a> · <a href="docs/media/en/lenta-screencast.mp4">67-second tour</a> · <a href="docs/USER-GUIDE.md">User guide</a></p>

<p align="center"><strong>English</strong> · <a href="README.ru.md">Русский</a> · <a href="docs/i18n/de.md">Deutsch</a> · <a href="docs/i18n/fr.md">Français</a> · <a href="docs/i18n/es.md">Español</a> · <a href="docs/i18n/it.md">Italiano</a> · <a href="docs/i18n/pt-BR.md">Português (Brasil)</a> · <a href="docs/i18n/ja.md">日本語</a> · <a href="docs/i18n/ko.md">한국어</a> · <a href="docs/i18n/zh-Hans.md">简体中文</a> · <a href="docs/i18n/pl.md">Polski</a> · <a href="docs/i18n/nl.md">Nederlands</a> · <a href="docs/i18n/zh-Hant.md">繁體中文</a> · <a href="docs/i18n/tr.md">Türkçe</a> · <a href="docs/i18n/id.md">Bahasa Indonesia</a> · <a href="docs/i18n/vi.md">Tiếng Việt</a> · <a href="docs/i18n/hi.md">हिन्दी</a> · <a href="docs/i18n/cs.md">Čeština</a> · <a href="docs/i18n/sv.md">Svenska</a> · <a href="docs/i18n/da.md">Dansk</a> · <a href="docs/i18n/nb.md">Norsk (bokmål)</a> · <a href="docs/i18n/kk.md">Қазақша</a></p>

Screenshots and tours are from [earlier versions](docs/MEDIA.md).

[![Image, link and note on the Lenta shelf](docs/media/en/panel-light.png)](docs/media/en/panel-light.png)

Copied a link, then copied a paragraph over it? Press <kbd>⌃⌘V</kbd> and select the link in your history. Press <kbd>Space</kbd> to preview it or <kbd>Return</kbd> to paste. Use <kbd>⌘1–9</kbd> to paste any of the first nine cards directly.

## Install

1. Download the [app ZIP](https://github.com/tsenilov/lenta-macos/releases/download/v0.5.32/Lenta-0.5.32-macOS.zip) and [SHA256SUMS](https://github.com/tsenilov/lenta-macos/releases/download/v0.5.32/SHA256SUMS) from [release 0.5.32](https://github.com/tsenilov/lenta-macos/releases/tag/v0.5.32). Run `shasum -a 256 -c SHA256SUMS` in the folder containing both files. Continue only if the ZIP passes with `OK`.
2. Unzip the app and move `Lenta.app` to Applications. If macOS blocks launch, keep its protections enabled and [build from source](CONTRIBUTING.md#build-and-test).
3. Open Lenta and choose **Start recording**. Copy a test sentence and open the shelf. Automatic paste needs Accessibility permission. Without it, select a card and finish with <kbd>⌘V</kbd>.

By default, Lenta checks GitHub Releases for [updates](docs/USER-GUIDE.md#13-permissions-and-updates) at launch and every six hours. No token is required. When a new version appears, choose **Update**. Sparkle verifies the archive signature before installation.

## Save a search as a smart collection

Save a filter for **links copied this week** to collect links from any browser. The editor counts matches across loaded histories before you save. For a trip, save a rule for “ticket” and type “Berlin” inside the collection. Clear the search to see all tickets again.

[![Searching for Berlin inside a saved Tickets collection](docs/media/en/smart-search.png)](docs/media/en/smart-search.png)

A smart collection follows your history as it changes. To keep a card beyond the retention period, pin it, favorite it or move it to a regular collection.

## Make the shelf yours

| [Compare four themes](docs/media/en/themes.png) | [Preview a rule](docs/media/en/smart-editor.png) |
|:---:|:---:|
| ![Four sample cards](docs/media/en/themes.png) | ![Ticket rule with three matches](docs/media/en/smart-editor.png) |

[Dark appearance](docs/media/en/panel-dark.png) · [Compact sidebar](docs/media/en/panel-compact.png) · [General settings](docs/media/en/settings.png) · [Sync settings](docs/media/en/sync.png) · [Updates](docs/media/en/updates.png) · [22 languages](docs/LOCALIZATION.md)

## Your history, your choice

- Work offline with encrypted local history for text, links, images and PDFs. No account is required.
- Pause recording or exclude a source app from a card. Exclusions start empty on a fresh install and existing exclusions are preserved during updates. A password copied as ordinary text can enter history. Review **Settings → Privacy** before copying sensitive data.
- To enable optional [Google Drive sync](docs/USER-GUIDE.md#10-connect-google-drive-and-another-mac) in the official release, open **Settings → Sync**, choose **Sign in with Google** and authorize access in your browser. Existing connections with valid authorization keep working. If sign-in is unavailable in your local build, [download the official release](https://github.com/tsenilov/lenta-macos/releases/tag/v0.5.32). For any manually selected Drive folder, compare pairing codes and approve key exchange on both Macs. The default hidden storage uses automatic exchange. Older versions can issue keys automatically. History and collections are encrypted before upload. Connected devices share preferences by default. You can turn sharing off per device. Saved search rules sync with collections.
- On first launch from Applications, Lenta enables launch at login. You can change this on each Mac under **General**.

[Privacy](PRIVACY.md) · [Build from source](CONTRIBUTING.md#build-and-test) · [Screenshots and tours](docs/MEDIA.md)

<details>
<summary>Preview the video tour (0.5.30)</summary>

[![Ten scenes from the English tour](docs/media/en/screencast-preview.gif)](docs/media/en/lenta-screencast.mp4)

</details>

[Release notes](docs/RELEASE-NOTES.md) · [Security](SECURITY.md) · [Contributing](CONTRIBUTING.md) · [License](LICENSE) · [Third-party notices](THIRD-PARTY.md)
