<p align="center"><a href="https://tsenilov.github.io/lenta/"><img src="../../Sources/Lenta/Resources/LentaRibbon.png" width="72" alt=""></a></p>
<h1 align="center">Lenta</h1>
<p align="center" dir="ltr"><a href="../../README.md" lang="en">English</a> · <a href="../../README.ru.md" lang="ru">Русский</a> · <a href="zh-Hans.md" lang="zh-Hans">简体中文</a> · <a href="hi.md" lang="hi">हिन्दी</a> · <a href="es.md" lang="es">Español</a> · <a href="ar.md" lang="ar">العربية</a> · <a href="fr.md" lang="fr">Français</a> · <a href="../LANGUAGES.md">Alle talen</a></p>
<p align="center"><strong>Je klembordgeschiedenis binnen handbereik</strong><br>macOS 14+ · 0.5.45 (65) · GPLv3</p>

De link van gisteren, een zin die je wilt citeren of een foto voor je volgende bericht. Lenta toont gekopieerde tekst, links, afbeeldingen en pdf’s als kaarten onderaan je scherm.

Kies <strong>Opname starten</strong> en kopieer iets. Met <kbd>⌃⌘V</kbd> open je het paneel. Druk op de spatiebalk voor een voorvertoning of gebruik <kbd>⌘1–9</kbd> om een van de eerste negen kaarten te plakken. Vanaf macOS 27.3 kies je in de instellingen van Lenta de doelapps waarvoor automatisch plakken is toegestaan. Zonder toestemming plak je zelf met <kbd>⌘V</kbd>.

[![Lenta · Je klembordgeschiedenis binnen handbereik](../media/guides/nl.png)](../media/guides/nl.png)

[Donkere modus](../media/en/panel-dark.png) · [Compact paneel](../media/en/panel-compact.png) · [Instellingen](../media/en/settings.png) · [Video (EN)](https://tsenilov.github.io/lenta/#demo) · [Video (RU)](https://tsenilov.github.io/lenta/ru.html#demo)

## Alle links van de afgelopen zeven dagen

Filter op links en kies de afgelopen week. Bewaar de filters als **slimme verzameling**. De inhoud wordt vanzelf bijgewerkt. Je ziet het aantal resultaten en kunt binnen de verzameling zoeken zonder de bewaarde regels te wijzigen.

Bekijk de thema’s voordat je er een kiest. Als je Lenta voor het eerst vanuit de map Apps opent, start de app voortaan bij het inloggen. Je kunt dit per Mac uitzetten.

## Privacy

Pauzeer de opname of sluit via het kaartmenu de bronapp uit voor toekomstige kopieën. Standaard is er geen app uitgesloten. De lokale geschiedenis is versleuteld en werkt zonder account. Schakel je versleutelde synchronisatie tussen je Macs in, dan gaan ook de zoektermen uit je bewaarde regels mee. Open in de officiële ondertekende versie de synchronisatie-instellingen, kies **Inloggen met Google** en geef toestemming in je browser. Bestaande verbindingen met geldige machtigingen blijven werken. Als aanmelden in je lokale build niet beschikbaar is, download je hieronder de officiële versie.

Vergelijk in alle handmatig gekozen Google Drive-mappen de koppelcodes en keur de sleuteluitwisseling op beide Macs goed. Oudere versies kunnen sleutels automatisch verstrekken. De voorbeelden zijn van versie 0.5.34. Voor gedeelde mappen moet je ook het vertrouwen bevestigen. In de standaard verborgen opslag is de uitwisseling automatisch.

## [Download Lenta voor macOS](https://github.com/tsenilov/lenta/releases/latest)

Download het ZIP-bestand en `SHA256SUMS` van dezelfde release. Voer in Terminal `shasum -a 256 -c SHA256SUMS` uit in de map met beide bestanden. Ga alleen verder bij `OK`.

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
