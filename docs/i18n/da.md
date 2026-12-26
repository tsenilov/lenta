<p align="center"><a href="https://tsenilov.github.io/lenta/"><img src="../../Sources/Lenta/Resources/LentaRibbon.png" width="72" alt=""></a></p>
<h1 align="center">Lenta</h1>
<p align="center" dir="ltr"><a href="../../README.md" lang="en">English</a> · <a href="../../README.ru.md" lang="ru">Русский</a> · <a href="zh-Hans.md" lang="zh-Hans">简体中文</a> · <a href="hi.md" lang="hi">हिन्दी</a> · <a href="es.md" lang="es">Español</a> · <a href="ar.md" lang="ar">العربية</a> · <a href="fr.md" lang="fr">Français</a> · <a href="../LANGUAGES.md">Alle sprog</a></p>
<p align="center"><strong>Udklipsholderens historik lige ved hånden</strong><br>macOS 14+ · 0.5.44 (64) · GPLv3</p>

Linket fra i går, en sætning du vil citere, eller billedet til din næste besked. Lenta viser kopieret tekst, links, billeder og PDF-filer som kort nederst på skærmen.

Vælg <strong>Start registrering</strong>, og kopiér noget. Åbn panelet med <kbd>⌃⌘V</kbd>. Tryk på mellemrumstasten for at se et eksempel eller på <kbd>⌘1–9</kbd> for at indsætte et af de første ni kort. I macOS 27.3 og nyere vælger du de apps, der må modtage automatisk indsætning, i Lentas indstillinger. Uden tilladelse afslutter du med <kbd>⌘V</kbd>.

[![Lenta · Udklipsholderens historik lige ved hånden](../media/guides/da.png)](../media/guides/da.png)

[Mørk tilstand](../media/en/panel-dark.png) · [Kompakt panel](../media/en/panel-compact.png) · [Indstillinger](../media/en/settings.png) · [Video (EN)](https://tsenilov.github.io/lenta/#demo) · [Video (RU)](https://tsenilov.github.io/lenta/ru.html#demo)

## Links fra de seneste syv dage

Filtrér efter links fra den seneste uge, og gem filtrene som en **smart samling**. Indholdet opdateres hver dag. Du kan se antallet af resultater og søge i samlingen uden at ændre de gemte regler.

Se temaerne, før du vælger. Første gang du åbner Lenta fra mappen Programmer, bliver automatisk start ved login slået til. Du kan slå det fra på hver enkelt Mac.

## Anonymitet

Sæt registreringen på pause, eller brug kortets menu til at udelukke kildeappen fra fremtidig registrering. Som standard er ingen apps udelukket. Den lokale historik er krypteret og fungerer uden en konto. Hvis du slår krypteret synkronisering til mellem dine Mac-computere, følger søgeordene fra gemte regler også med. I den officielle signerede udgave skal du åbne synkroniseringsindstillingerne, vælge **Log ind med Google** og give adgang i browseren. Eksisterende forbindelser med gyldig autorisation virker fortsat. Hvis login ikke er muligt i din lokale build, kan du hente den officielle udgave nedenfor.

I alle manuelt valgte Google Drive-mapper skal du kontrollere parringskoderne og godkende nøgleudvekslingen på begge Mac-computere. Ældre versioner kan udstede nøgler automatisk. Forhåndsvisningerne er fra 0.5.34. Delte mapper kræver også bekræftelse af tillid. I det skjulte standardlager sker udvekslingen automatisk.

## [Hent Lenta til macOS](https://github.com/tsenilov/lenta/releases/latest)

Hent ZIP-filen og `SHA256SUMS` fra samme udgivelse. Kør `shasum -a 256 -c SHA256SUMS` i Terminal i mappen med begge filer. Fortsæt kun, hvis resultatet er `OK`.

Pak ZIP-filen ud, og flyt `Lenta.app` til Programmer. Hvis macOS blokerer appen, skal du lade beskyttelsen være slået til og bygge appen fra kildekoden.

Lenta søger automatisk efter nye versioner på GitHub uden et token. Vælg **Opdater** for at installere.

**Indstillinger → Opdateringer** · Søg efter opdateringer · Kontrollér automatisk

## Installer fra kildekoden

Åbn en separat grafisk session på en Mac med Apple Silicon, Xcode og Python 3. Kør kommandoen i projektets rodmappe.

```sh
bash scripts/build-app.sh
```

Flyt `dist/Lenta.app` til `/Applications`, og åbn appen.

[Vejledning (EN)](../USER-GUIDE.md) · [Vejledning (RU)](../USER-GUIDE.ru.md) · [Installer fra kildekoden (EN)](../../CONTRIBUTING.md#build-and-test) · [Anonymitet (EN)](../../PRIVACY.md) · [Sikkerhed (EN)](../../SECURITY.md) · [GPLv3](../../LICENSE)
