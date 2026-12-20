<p align="center"><img src="../../Sources/Lenta/Resources/LentaRibbon.png" width="72" alt=""></p>
<h1 align="center">Lenta</h1>
<p align="center"><strong>Zwischenablage mit Gedächtnis</strong><br>macOS 14+ · 0.5.32 (52) · GPLv3</p>

<p align="center"><a href="../../README.md">English</a> · <a href="../../README.ru.md">Русский</a> · <strong>Deutsch</strong> · <a href="fr.md">Français</a> · <a href="es.md">Español</a> · <a href="it.md">Italiano</a> · <a href="pt-BR.md">Português (Brasil)</a> · <a href="ja.md">日本語</a> · <a href="ko.md">한국어</a> · <a href="zh-Hans.md">简体中文</a> · <a href="pl.md">Polski</a> · <a href="nl.md">Nederlands</a> · <a href="zh-Hant.md">繁體中文</a> · <a href="tr.md">Türkçe</a> · <a href="id.md">Bahasa Indonesia</a> · <a href="vi.md">Tiếng Việt</a> · <a href="hi.md">हिन्दी</a> · <a href="cs.md">Čeština</a> · <a href="sv.md">Svenska</a> · <a href="da.md">Dansk</a> · <a href="nb.md">Norsk (bokmål)</a> · <a href="kk.md">Қазақша</a></p>

Der Link von gestern, ein Satz aus einer Notiz, das Bild für die nächste Nachricht. Lenta zeigt kopierte Texte, Links, Bilder und PDFs als Karten am unteren Bildschirmrand.

Wähle <strong>Aufzeichnung starten</strong> und kopiere etwas. <kbd>⌃⌘V</kbd> öffnet die Leiste. Mit der Leertaste siehst du die ganze Karte, mit <kbd>⌘1–9</kbd> fügst du eine der ersten neun ein. Ohne Zugriff auf die Bedienungshilfen drückst du danach <kbd>⌘V</kbd>.

[![Lenta · Zwischenablage mit Gedächtnis](../media/guides/de.png)](../media/guides/de.png)

[Dunkle Ansicht](../media/en/panel-dark.png) · [Kompakte Leiste](../media/en/panel-compact.png) · [Einstellungen](../media/en/settings.png) · [Video (EN)](../media/en/lenta-screencast.mp4) · [Video (RU)](../media/ru/lenta-screencast.mp4)

## Die Links der letzten Woche

Speichere die Filter „Links“ und „Letzte Woche“ als **intelligente Sammlung**. Sie aktualisiert sich automatisch. Die Trefferzahl siehst du direkt in der Sammlung. Suche dort nach einem Wort, ohne die gespeicherten Regeln zu ändern.

Vergleiche die Designs in der Vorschau. Beim ersten Start aus dem Programme-Ordner aktiviert Lenta den Start bei der Anmeldung. Du kannst ihn auf jedem Mac einzeln ausschalten.

## Datenschutz

Du kannst die Aufzeichnung pausieren oder über das Kartenmenü die Quell-App von künftigen Aufzeichnungen ausschließen. Anfangs ist keine App ausgeschlossen. Der Verlauf wird lokal verschlüsselt und funktioniert ohne Konto. Wenn du die verschlüsselte Synchronisierung aktivierst, werden auch die Suchbegriffe gespeicherter Regeln zwischen deinen Macs übertragen. Öffne in der offiziellen signierten Version die Synchronisierungseinstellungen, wähle **Mit Google anmelden** und bestätige den Zugriff im Browser. Bestehende Verbindungen mit gültiger Autorisierung funktionieren weiter. Falls deine lokale Version keine Anmeldung ermöglicht, lade die offizielle Version unten herunter.

In jedem manuell ausgewählten Google-Drive-Ordner musst du die Kopplungscodes vergleichen und den Schlüsselaustausch auf beiden Macs bestätigen. Ältere Versionen können Schlüssel automatisch ausgeben. Die Vorschauen stammen aus Version 0.5.30. Freigegebene Ordner erfordern zusätzlich eine Vertrauensbestätigung. Im standardmäßigen verborgenen Speicher erfolgt der Austausch automatisch.

## [Lenta für macOS herunterladen](https://github.com/tsenilov/lenta-macos/releases/download/v0.5.32/Lenta-0.5.32-macOS.zip) · [SHA256SUMS](https://github.com/tsenilov/lenta-macos/releases/download/v0.5.32/SHA256SUMS)

Entpacke die ZIP-Datei und verschiebe `Lenta.app` in den Ordner „Programme“. Falls macOS den Start blockiert, lass die Schutzfunktionen aktiviert und erstelle die App aus dem Quellcode.

Lenta sucht automatisch und ohne Token auf GitHub nach neuen Versionen. Wähle zum Installieren **Aktualisieren**.

**Einstellungen → Updates** · Nach Updates suchen · Automatisch prüfen

## Installation aus dem Quellcode

Führe diesen Befehl im Projektordner auf einem Mac mit Apple Silicon, Xcode und Python 3 in einer eigenen grafischen Sitzung aus.

```sh
bash scripts/build-app.sh
```

Verschiebe `dist/Lenta.app` nach `/Applications` und öffne die App.

[Handbuch (EN)](../USER-GUIDE.md) · [Handbuch (RU)](../USER-GUIDE.ru.md) · [Installation aus dem Quellcode (EN)](../../CONTRIBUTING.md#build-and-test) · [Datenschutz (EN)](../../PRIVACY.md) · [Sicherheit (EN)](../../SECURITY.md) · [GPLv3](../../LICENSE)
