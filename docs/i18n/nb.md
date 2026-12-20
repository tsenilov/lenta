<p align="center"><img src="../../Sources/Lenta/Resources/LentaRibbon.png" width="72" alt=""></p>
<h1 align="center">Lenta</h1>
<p align="center"><strong>Utklippstavlens historikk rett ved hånden</strong><br>macOS 14+ · 0.5.32 (52) · GPLv3</p>

<p align="center"><a href="../../README.md">English</a> · <a href="../../README.ru.md">Русский</a> · <a href="de.md">Deutsch</a> · <a href="fr.md">Français</a> · <a href="es.md">Español</a> · <a href="it.md">Italiano</a> · <a href="pt-BR.md">Português (Brasil)</a> · <a href="ja.md">日本語</a> · <a href="ko.md">한국어</a> · <a href="zh-Hans.md">简体中文</a> · <a href="pl.md">Polski</a> · <a href="nl.md">Nederlands</a> · <a href="zh-Hant.md">繁體中文</a> · <a href="tr.md">Türkçe</a> · <a href="id.md">Bahasa Indonesia</a> · <a href="vi.md">Tiếng Việt</a> · <a href="hi.md">हिन्दी</a> · <a href="cs.md">Čeština</a> · <a href="sv.md">Svenska</a> · <a href="da.md">Dansk</a> · <strong>Norsk (bokmål)</strong> · <a href="kk.md">Қазақша</a></p>

Lenken fra i går, en setning du vil sitere, eller bildet til den neste meldingen. Lenta viser kopiert tekst, lenker, bilder og PDF-filer som kort nederst på skjermen.

Velg <strong>Start registrering</strong> og kopier noe. Åpne panelet med <kbd>⌃⌘V</kbd>. Trykk på mellomromstasten for å forhåndsvise et kort eller på <kbd>⌘1–9</kbd> for å lime inn ett av de ni første kortene. Uten tilgang til tilgjengelighetsfunksjonene fullfører du med <kbd>⌘V</kbd>.

[![Lenta · Utklippstavlens historikk rett ved hånden](../media/guides/nb.png)](../media/guides/nb.png)

[Mørk modus](../media/en/panel-dark.png) · [Kompakt panel](../media/en/panel-compact.png) · [Innstillinger](../media/en/settings.png) · [Video (EN)](../media/en/lenta-screencast.mp4) · [Video (RU)](../media/ru/lenta-screencast.mp4)

## Lenker fra de siste sju dagene

Filtrer fram lenkene fra den siste uken og lagre filtrene som en **smart samling**. Innholdet oppdateres hver dag. Du kan se antall treff og søke i samlingen uten å endre de lagrede reglene.

Forhåndsvis temaene før du velger. Første gang du åpner Lenta fra Programmer-mappen, slås automatisk oppstart ved innlogging på. Du kan slå den av på hver enkelt Mac.

## Personvern

Sett registreringen på pause eller bruk kortmenyen til å utelate kildeappen fra fremtidig registrering. I utgangspunktet er ingen apper utelatt. Den lokale historikken er kryptert og fungerer uten konto. Hvis du slår på kryptert synkronisering mellom Macene dine, følger også søkeordene i de lagrede reglene med. I den offisielle signerte utgaven åpner du synkroniseringsinnstillingene, velger **Logg på med Google** og gir tilgang i nettleseren. Eksisterende tilkoblinger med gyldig autorisasjon fortsetter å fungere. Hvis pålogging er utilgjengelig i den lokale byggversjonen, kan du laste ned den offisielle utgaven nedenfor.

I alle manuelt valgte Google Drive-mapper må du sammenligne paringskodene og godkjenne nøkkelutvekslingen på begge Mac-ene. Eldre versjoner kan utstede nøkler automatisk. Forhåndsvisningene er fra versjon 0.5.30. Delte mapper krever også bekreftelse av tillit. I den skjulte standardlagringen skjer utvekslingen automatisk.

## [Last ned Lenta for macOS](https://github.com/tsenilov/lenta-macos/releases/download/v0.5.32/Lenta-0.5.32-macOS.zip) · [SHA256SUMS](https://github.com/tsenilov/lenta-macos/releases/download/v0.5.32/SHA256SUMS)

Pakk ut ZIP-filen og flytt `Lenta.app` til Programmer. Hvis macOS blokkerer oppstarten, lar du beskyttelsen være på og bygger appen fra kildekoden.

Lenta ser automatisk etter nye versjoner på GitHub uten token. Velg **Oppdater** for å installere.

**Innstillinger → Oppdateringer** · Se etter oppdateringer · Kontroller automatisk

## Installer fra kildekoden

Åpne en egen grafisk økt på en Mac med Apple Silicon, Xcode og Python 3. Kjør kommandoen i rotmappen til prosjektet.

```sh
bash scripts/build-app.sh
```

Flytt `dist/Lenta.app` til `/Applications` og åpne appen.

[Veiledning (EN)](../USER-GUIDE.md) · [Veiledning (RU)](../USER-GUIDE.ru.md) · [Installer fra kildekoden (EN)](../../CONTRIBUTING.md#build-and-test) · [Personvern (EN)](../../PRIVACY.md) · [Sikkerhet (EN)](../../SECURITY.md) · [GPLv3](../../LICENSE)
