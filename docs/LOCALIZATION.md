# Interface localization

Lenta has **22 interface locale choices**, each with all **754 messages** in the runtime catalog. The Russian message keys remain stable source identifiers; the primary repository documentation and release notes are English.

| Locale | Interface name | Messages | Guide |
| --- | --- | ---: | --- |
| en | English | 754 | [English](../README.md) |
| ru | Русский | 754 | [Русский](../README.ru.md) |
| de | Deutsch | 754 | [Deutsch](i18n/de.md) |
| fr | Français | 754 | [Français](i18n/fr.md) |
| es | Español | 754 | [Español](i18n/es.md) |
| it | Italiano | 754 | [Italiano](i18n/it.md) |
| pt-BR | Português (Brasil) | 754 | [Português (Brasil)](i18n/pt-BR.md) |
| ja | 日本語 | 754 | [日本語](i18n/ja.md) |
| ko | 한국어 | 754 | [한국어](i18n/ko.md) |
| zh-Hans | 简体中文 | 754 | [简体中文](i18n/zh-Hans.md) |
| pl | Polski | 754 | [Polski](i18n/pl.md) |
| nl | Nederlands | 754 | [Nederlands](i18n/nl.md) |
| zh-Hant | 繁體中文 | 754 | [繁體中文](i18n/zh-Hant.md) |
| tr | Türkçe | 754 | [Türkçe](i18n/tr.md) |
| id | Bahasa Indonesia | 754 | [Bahasa Indonesia](i18n/id.md) |
| vi | Tiếng Việt | 754 | [Tiếng Việt](i18n/vi.md) |
| hi | हिन्दी | 754 | [हिन्दी](i18n/hi.md) |
| cs | Čeština | 754 | [Čeština](i18n/cs.md) |
| sv | Svenska | 754 | [Svenska](i18n/sv.md) |
| da | Dansk | 754 | [Dansk](i18n/da.md) |
| nb | Norsk (bokmål) | 754 | [Norsk (bokmål)](i18n/nb.md) |
| kk | Қазақша | 754 | [Қазақша](i18n/kk.md) |

Language choices show their native names. Check the layout in the app as well as the message count.

## Runtime behavior

- Settings → General → Interface language offers System default and explicit choices.
- The choice is stored locally and applies after restart, keeping menus and messages consistent within a process. Unsupported preferences fall back to English.
- Portuguese regional preferences select Brazilian Portuguese. Chinese script preferences take precedence over region: Hant selects Traditional Chinese and Hans selects Simplified Chinese. Taiwan, Hong Kong and Macao select Traditional Chinese without an explicit script. Unicode extensions do not change that resolution.
- Generic Norwegian selects Bokmål; Nynorsk is unsupported. Kazakh preferences such as `kk-KZ` select Қазақша.
- Dates use the selected locale. Mouse tuning values use its decimal formatting. Native system dialogs can independently follow the macOS language.
- `LENTA_LANGUAGE=<locale>` selects the language in isolated test processes without changing saved preferences.
- Built-in labels are translated; clipboard content, user-entered device/collection names, persistent IDs, settings schema and sync protocol are not.
- Numeric placeholder substitution is a single pass. User content containing `{1}` or `%@` remains literal.

## Release notes

The app displays Russian notes for Russian UI and English notes for every other UI language, independently of macOS language preferences. The [English](RELEASE-NOTES.md) and [Russian](RELEASE-NOTES.ru.md) notes correspond to separate `xml:lang` descriptions in the appcast. Older bilingual descriptions are split for the app's selected language.

## Validation and translator workflow

`Sources/LentaCore/Resources/LentaLocalizations.json` is copied into the signed app. SwiftPM uses the core resource bundle. No translation service or runtime dependency is added.

```sh
python3 scripts/check-localizations.py
python3 scripts/test-translations.py
python3 scripts/translations.py export --all
python3 scripts/translations.py export --locale kk
```

The checker requires a nonempty translation for every active locale, validates numeric/printf placeholders, rejects Russian text in English, and checks literal source calls. Native core tests require complete coverage for every active locale.

The exporter creates working files for the 20 locales other than English and Russian. Each contains all 754 keys, English source, original translations, a source fingerprint and required placeholders. Edit only `translation`, preserving keys, source text, fingerprint and format tokens.

```sh
python3 scripts/translations.py validate dist/translations/kk.json
python3 scripts/translations.py import dist/translations/kk.json
python3 scripts/check-localizations.py
```

Import validates every entry before replacing a file and rejects stale English sources, unknown or duplicate keys, edited source text, placeholder errors and conflicting translations. Empty fields never erase a translation. Draft-only catalogs do not activate a new interface language.

## Native layout fixtures

The local Mac workflow can capture every active language using separate temporary preferences, a unique pasteboard and synthetic history. It exercises seven settings pages at 760/560 points, narrow/wide toolbar layouts and update actions for all 22 choices. The separate marketing shelf fixture captures light/dark appearances only for English and Russian; it intentionally skips the other 20 choices. The fixtures use synthetic data.

```sh
LENTA_LANGUAGE=kk swift test --filter 'SidebarLayoutTests|LocalizedMediaTests|ReleaseNoteLanguageTests'
```

Images are written under `dist/qa/`. General layout screenshots may display
the XCTest host version. See [media provenance](MEDIA.md) for the source of
each screenshot and screencast used in the README files.
