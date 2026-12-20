# Screenshots and video tours

**Lenta 0.5.32 · build 52**

The media below are from earlier releases. The Google sign-in screenshots show 0.5.31 (build 51). The other screenshots,
20 localized shelf previews and both video tours are from 0.5.30 (build 50).

Both tours show native views from isolated test windows. The fixtures use a
temporary library, a private pasteboard and synthetic examples. The video
steps through ten stills, including smart collections, theme samples, app exclusions,
wheel settings and keyboard shortcuts. No desktop or audio is recorded.

| English | Русский |
|---|---|
| [![English preview](media/en/screencast-preview.gif)](media/en/lenta-screencast.mp4) | [![Русское превью](media/ru/screencast-preview.gif)](media/ru/lenta-screencast.mp4) |
| [MP4](media/en/lenta-screencast.mp4) · [Manifest](media/en/screencast-manifest.json) | [MP4](media/ru/lenta-screencast.mp4) · [Манифест](media/ru/screencast-manifest.json) |

[Sync settings](media/en/sync.png) · [Синхронизация](media/ru/sync.png)

[Update settings](media/en/updates.png) · [Настройки обновлений](media/ru/updates.png)

## Reproduce the captures

Run from the root of the project on an Apple Silicon Mac with a graphical session. The
accessibility reader needs permission to inspect its parent test window.
Use a fresh output directory for each run.

```sh
set -eu
work="$(mktemp -d)"
swiftc scripts/read-fixture-accessibility.swift -o "$work/reader"
for lang in en ru; do
  mkdir -p "$work/$lang/Library/Preferences"
  CFFIXED_USER_HOME="$work/$lang" LENTA_LANGUAGE="$lang" \
    LENTA_SETTINGS_PREVIEWS=1 LENTA_AX_READER="$work/reader" \
    swift test --filter 'LocalizedMediaTests|SidebarLayoutTests/testSettingsPagesKeepNativeOverlayAtSmallWindowHeight|SettingsHelpTests'
  swift docs/media/tools/settings-tour.swift "$lang" "$work/$lang"
  swift docs/media/tools/verify-and-preview.swift "$work/$lang/lenta-screencast.mp4" "$work/$lang"
done
```

To reproduce the 20 other language previews, set `LENTA_GUIDE_PREVIEW=1` and
`LENTA_LANGUAGE` to the [locale code](LOCALIZATION.md). With an isolated
`CFFIXED_USER_HOME`, run `swift test --filter LocalizedMediaTests/testLanguageGuideShelf`.
Review `dist/qa/guide-{lang}.png` before using it in `media/guides/`.

The shelf images come from `dist/qa/media-{lang}-panel-*.png`. The General
settings screenshot uses `dist/qa/sidebar/{lang}-all-0-760.png`. The verifier
decodes the video, checks timing and dimensions, and exports a contact sheet
and preview. Review both languages before replacing the published examples.
