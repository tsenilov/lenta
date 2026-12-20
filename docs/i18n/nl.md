<p align="center"><img src="../../Sources/Lenta/Resources/LentaRibbon.png" width="72" alt=""></p>
<h1 align="center">Lenta</h1>
<p align="center"><strong>Je klembordgeschiedenis binnen handbereik</strong><br>macOS 14+ · 0.5.32 (52) · GPLv3</p>

<p align="center"><a href="../../README.md">English</a> · <a href="../../README.ru.md">Русский</a> · <a href="de.md">Deutsch</a> · <a href="fr.md">Français</a> · <a href="es.md">Español</a> · <a href="it.md">Italiano</a> · <a href="pt-BR.md">Português (Brasil)</a> · <a href="ja.md">日本語</a> · <a href="ko.md">한국어</a> · <a href="zh-Hans.md">简体中文</a> · <a href="pl.md">Polski</a> · <strong>Nederlands</strong> · <a href="zh-Hant.md">繁體中文</a> · <a href="tr.md">Türkçe</a> · <a href="id.md">Bahasa Indonesia</a> · <a href="vi.md">Tiếng Việt</a> · <a href="hi.md">हिन्दी</a> · <a href="cs.md">Čeština</a> · <a href="sv.md">Svenska</a> · <a href="da.md">Dansk</a> · <a href="nb.md">Norsk (bokmål)</a> · <a href="kk.md">Қазақша</a></p>

De link van gisteren, een zin die je wilt citeren of een foto voor je volgende bericht. Lenta toont gekopieerde tekst, links, afbeeldingen en pdf’s als kaarten onderaan je scherm.

Kies <strong>Opname starten</strong> en kopieer iets. Met <kbd>⌃⌘V</kbd> open je het paneel. Druk op de spatiebalk voor een voorvertoning of gebruik <kbd>⌘1–9</kbd> om een van de eerste negen kaarten te plakken. Zonder toestemming voor toegankelijkheid plak je zelf met <kbd>⌘V</kbd>.

[![Lenta · Je klembordgeschiedenis binnen handbereik](../media/guides/nl.png)](../media/guides/nl.png)

[Donkere modus](../media/en/panel-dark.png) · [Compact paneel](../media/en/panel-compact.png) · [Instellingen](../media/en/settings.png) · [Video (EN)](../media/en/lenta-screencast.mp4) · [Video (RU)](../media/ru/lenta-screencast.mp4)

## Alle links van de afgelopen zeven dagen

Filter op links en kies de afgelopen week. Bewaar de filters als **slimme verzameling**. De inhoud wordt vanzelf bijgewerkt. Je ziet het aantal resultaten en kunt binnen de verzameling zoeken zonder de bewaarde regels te wijzigen.

Bekijk de thema’s voordat je er een kiest. Als je Lenta voor het eerst vanuit de map Apps opent, start de app voortaan bij het inloggen. Je kunt dit per Mac uitzetten.

## Privacy

Pauzeer de opname of sluit via het kaartmenu de bronapp uit voor toekomstige kopieën. Standaard is er geen app uitgesloten. De lokale geschiedenis is versleuteld en werkt zonder account. Schakel je versleutelde synchronisatie tussen je Macs in, dan gaan ook de zoektermen uit je bewaarde regels mee. Open in de officiële ondertekende versie de synchronisatie-instellingen, kies **Inloggen met Google** en geef toestemming in je browser. Bestaande verbindingen met geldige machtigingen blijven werken. Als aanmelden in je lokale build niet beschikbaar is, download je hieronder de officiële versie.

Vergelijk in alle handmatig gekozen Google Drive-mappen de koppelcodes en keur de sleuteluitwisseling op beide Macs goed. Oudere versies kunnen sleutels automatisch verstrekken. De voorbeelden zijn van versie 0.5.30. Voor gedeelde mappen moet je ook het vertrouwen bevestigen. In de standaard verborgen opslag is de uitwisseling automatisch.

## [Download Lenta voor macOS](https://github.com/tsenilov/lenta-macos/releases/download/v0.5.32/Lenta-0.5.32-macOS.zip) · [SHA256SUMS](https://github.com/tsenilov/lenta-macos/releases/download/v0.5.32/SHA256SUMS)

Pak het ZIP-bestand uit en verplaats `Lenta.app` naar Apps. Als macOS de app blokkeert, laat de beveiliging dan aan en bouw de app vanuit de broncode.

Lenta controleert automatisch zonder token of er een nieuwe versie op GitHub staat. Kies **Werk bij** om die te installeren.

**Instellingen → Updates** · Controleer op updates · Controleer automatisch

## Installeren vanuit de broncode

Open op een Mac met Apple Silicon, Xcode en Python 3 een aparte grafische sessie en voer deze opdracht uit in de hoofdmap van het project.

```sh
bash scripts/build-app.sh
```

Verplaats `dist/Lenta.app` naar `/Applications` en open de app.

[Handleiding (EN)](../USER-GUIDE.md) · [Handleiding (RU)](../USER-GUIDE.ru.md) · [Installeren vanuit de broncode (EN)](../../CONTRIBUTING.md#build-and-test) · [Privacy (EN)](../../PRIVACY.md) · [Beveiliging (EN)](../../SECURITY.md) · [GPLv3](../../LICENSE)
