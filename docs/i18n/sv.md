<p align="center"><a href="https://tsenilov.github.io/lenta/"><img src="../../Sources/Lenta/Resources/LentaRibbon.png" width="72" alt=""></a></p>
<h1 align="center">Lenta</h1>
<p align="center" dir="ltr"><a href="../../README.md" lang="en">English</a> · <a href="../../README.ru.md" lang="ru">Русский</a> · <a href="zh-Hans.md" lang="zh-Hans">简体中文</a> · <a href="hi.md" lang="hi">हिन्दी</a> · <a href="es.md" lang="es">Español</a> · <a href="ar.md" lang="ar">العربية</a> · <a href="fr.md" lang="fr">Français</a> · <a href="../LANGUAGES.md">Alla språk</a></p>
<p align="center"><strong>Urklippshistoriken nära till hands</strong><br>macOS 14+ · 0.5.46 (66) · GPLv3</p>

Länken från i går, en mening du vill citera eller bilden till nästa meddelande. Lenta visar kopierad text, länkar, bilder och pdf-filer som kort längst ned på skärmen.

Välj <strong>Börja registrera</strong> och kopiera något. Öppna panelen med <kbd>⌃⌘V</kbd>. Tryck på mellanslag för att förhandsvisa ett kort eller på <kbd>⌘1–9</kbd> för att klistra in ett av de nio första korten. Från macOS 27.3 väljer du i Lentas inställningar vilka målprogram som får automatisk inklistring. Utan behörighet avslutar du med <kbd>⌘V</kbd>.

[![Lenta · Urklippshistoriken nära till hands](../media/guides/sv.png)](../media/guides/sv.png)

[Mörkt läge](../media/en/panel-dark.png) · [Kompakt panel](../media/en/panel-compact.png) · [Inställningar](../media/en/settings.png) · [Video (EN)](https://tsenilov.github.io/lenta/#demo) · [Video (RU)](https://tsenilov.github.io/lenta/ru.html#demo)

## Länkar från de senaste sju dagarna

Filtrera fram den senaste veckans länkar och spara filtren som en **smart samling**. Innehållet uppdateras varje dag. Du kan se antalet träffar och söka i samlingen utan att ändra de sparade reglerna.

Förhandsvisa teman innan du väljer. Första gången du öppnar Lenta från mappen Program aktiveras automatisk start vid inloggning. Du kan stänga av den separat på varje Mac.

## Integritet

Pausa registreringen eller välj i kortets meny att undanta källappen från framtida registrering. Från början är inga appar undantagna. Den lokala historiken är krypterad och fungerar utan konto. Om du aktiverar krypterad synkronisering mellan dina Mac-datorer följer även sökorden i sparade regler med. I den officiella signerade versionen öppnar du synkroniseringsinställningarna, väljer **Logga in med Google** och godkänner åtkomst i webbläsaren. Befintliga anslutningar med giltig behörighet fortsätter att fungera. Om inloggning inte är tillgänglig i ditt lokala bygge kan du hämta den officiella versionen nedan.

I alla manuellt valda Google Drive-mappar ska du jämföra parkopplingskoderna och godkänna nyckelutbytet på båda Mac-datorerna. Äldre versioner kan lämna ut nycklar automatiskt. Förhandsvisningarna är från version 0.5.34. Delade mappar kräver även bekräftelse av tillit. I den dolda standardlagringen sker utbytet automatiskt.

## [Hämta Lenta för macOS](https://github.com/tsenilov/lenta/releases/latest)

Hämta ZIP-filen och `SHA256SUMS` från samma utgåva. Kör `shasum -a 256 -c SHA256SUMS` i Terminal i mappen med båda filerna. Fortsätt bara om resultatet är `OK`.

Packa upp ZIP-filen och flytta `Lenta.app` till Program. Om macOS blockerar starten ska du låta skyddet vara aktiverat och bygga appen från källkoden.

Lenta söker automatiskt efter nya versioner på GitHub utan token. Välj **Uppdatera** för att installera.

**Inställningar → Uppdateringar** · Sök efter uppdateringar · Kontrollera automatiskt

## Installera från källkod

Öppna en separat grafisk session på en Mac med Apple Silicon, Xcode och Python 3. Kör kommandot i projektets rotmapp.

```sh
bash scripts/build-app.sh
```

Flytta `dist/Lenta.app` till `/Applications` och öppna appen.

[Handbok (EN)](../USER-GUIDE.md) · [Handbok (RU)](../USER-GUIDE.ru.md) · [Installera från källkod (EN)](../../CONTRIBUTING.md#build-and-test) · [Integritet (EN)](../../PRIVACY.md) · [Säkerhet (EN)](../../SECURITY.md) · [GPLv3](../../LICENSE)
