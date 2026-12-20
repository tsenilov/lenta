# Screenshots and video tours

**Lenta 0.5.35 · build 55**

The two 20-second demos show 0.5.35. The screenshot gallery, localized shelf previews and 67-second tours were captured in 0.5.34.

The longer tours show native views from isolated test windows. The fixtures use a
temporary library, a private pasteboard and synthetic examples. The video
steps through ten stills, including smart collections, theme samples, app exclusions,
wheel settings and keyboard shortcuts. No desktop or audio is recorded.

| English | Русский |
|---|---|
| [![English preview](media/en/screencast-preview.gif)](media/en/lenta-screencast.mp4) | [![Русское превью](media/ru/screencast-preview.gif)](media/ru/lenta-screencast.mp4) |
| [MP4](media/en/lenta-screencast.mp4) · [Manifest](media/en/screencast-manifest.json) | [MP4](media/ru/lenta-screencast.mp4) · [Манифест](media/ru/screencast-manifest.json) |

[Sync settings](media/en/sync.png) · [Синхронизация](media/ru/sync.png)

[Update settings](media/en/updates.png) · [Настройки обновлений](media/ru/updates.png)

## A trip to Porto

The [English demo](https://tsenilov.github.io/lenta/#demo) and [Russian demo](https://tsenilov.github.io/lenta/ru.html#demo) show how to preview an image, save a favorite, find a train ticket in a smart collection and paste it with ⌘2. They also show link search and themes. The Lenta windows use isolated test data from 0.5.35. The trip, destination note, pointer and motion graphics are staged for the demo.

The site serves silent 1680 × 864 video at 30 fps and respects reduced motion and data saving settings. The README uses a looping WebP at 1050 × 540 and 24 fps.

| English | Русский |
|---|---|
| [History](media/en/porto-history.png) | [История](media/ru/porto-history.png) |
| [Smart collection](media/en/porto-tickets.png) | [Умная коллекция](media/ru/porto-tickets.png) |
| [Dark mode](media/en/porto-dark.png) | [Тёмная тема](media/ru/porto-dark.png) |
| [Animated preview](media/en/flow.webp) | [Анимированное превью](media/ru/flow.webp) |

## Reproduce the original 67-second tours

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
