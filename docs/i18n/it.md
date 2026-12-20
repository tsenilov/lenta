<p align="center"><img src="../../Sources/Lenta/Resources/LentaRibbon.png" width="72" alt=""></p>
<h1 align="center">Lenta</h1>
<p align="center"><strong>La cronologia degli appunti a portata di mano</strong><br>macOS 14+ · 0.5.32 (52) · GPLv3</p>

<p align="center"><a href="../../README.md">English</a> · <a href="../../README.ru.md">Русский</a> · <a href="de.md">Deutsch</a> · <a href="fr.md">Français</a> · <a href="es.md">Español</a> · <strong>Italiano</strong> · <a href="pt-BR.md">Português (Brasil)</a> · <a href="ja.md">日本語</a> · <a href="ko.md">한국어</a> · <a href="zh-Hans.md">简体中文</a> · <a href="pl.md">Polski</a> · <a href="nl.md">Nederlands</a> · <a href="zh-Hant.md">繁體中文</a> · <a href="tr.md">Türkçe</a> · <a href="id.md">Bahasa Indonesia</a> · <a href="vi.md">Tiếng Việt</a> · <a href="hi.md">हिन्दी</a> · <a href="cs.md">Čeština</a> · <a href="sv.md">Svenska</a> · <a href="da.md">Dansk</a> · <a href="nb.md">Norsk (bokmål)</a> · <a href="kk.md">Қазақша</a></p>

Il link di ieri, una frase da citare, l’immagine per il prossimo messaggio. Lenta raccoglie testi, link, immagini e PDF copiati in una fila di schede in fondo allo schermo.

Scegli <strong>Avvia registrazione</strong> e copia qualcosa. Apri la barra con <kbd>⌃⌘V</kbd>. Premi la barra spaziatrice per vedere l’anteprima o <kbd>⌘1–9</kbd> per incollare una delle prime nove schede. Senza il permesso di accessibilità, completa l’operazione con <kbd>⌘V</kbd>.

[![Lenta · La cronologia degli appunti a portata di mano](../media/guides/it.png)](../media/guides/it.png)

[Aspetto scuro](../media/en/panel-dark.png) · [Barra compatta](../media/en/panel-compact.png) · [Impostazioni](../media/en/settings.png) · [Video (EN)](../media/en/lenta-screencast.mp4) · [Video (RU)](../media/ru/lenta-screencast.mp4)

## Ritrova i link degli ultimi sette giorni

Filtra i link per data e salva i filtri come **raccolta smart**. La raccolta si aggiorna da sola. Puoi vedere quanti risultati contiene e cercare al suo interno senza cambiare le regole salvate.

Confronta i temi in anteprima. La prima volta che apri Lenta dalla cartella Applicazioni si attiva l’avvio al login. Puoi disattivarlo su ogni Mac.

## Privacy

Metti in pausa la registrazione o escludi l’app di origine dal menu di una scheda per le copie successive. All’inizio non ci sono esclusioni. La cronologia locale è cifrata e funziona senza account. Se attivi la sincronizzazione cifrata tra i tuoi Mac, vengono sincronizzati anche i termini di ricerca delle regole salvate. Nella versione ufficiale firmata, apri le impostazioni di sincronizzazione, scegli **Accedi con Google** e autorizza l’accesso nel browser. Le connessioni esistenti con autorizzazione valida continuano a funzionare. Se la tua build locale non consente l’accesso, scarica la versione ufficiale qui sotto.

In ogni cartella Google Drive selezionata manualmente, confronta i codici di abbinamento e approva lo scambio delle chiavi su entrambi i Mac. Le versioni precedenti possono distribuire le chiavi automaticamente. Le anteprime provengono dalla versione 0.5.30. Le cartelle condivise richiedono anche la conferma di attendibilità. Nello spazio di archiviazione nascosto predefinito lo scambio è automatico.

## [Scarica Lenta per macOS](https://github.com/tsenilov/lenta-macos/releases/download/v0.5.32/Lenta-0.5.32-macOS.zip) · [SHA256SUMS](https://github.com/tsenilov/lenta-macos/releases/download/v0.5.32/SHA256SUMS)

Estrai il file ZIP e sposta `Lenta.app` in Applicazioni. Se macOS blocca l’apertura, lascia attive le protezioni e compila l’app dai sorgenti.

Lenta cerca automaticamente nuove versioni su GitHub senza token. Per installare un aggiornamento, scegli **Aggiorna**.

**Impostazioni → Aggiornamenti** · Cerca aggiornamenti · Verifica automaticamente

## Installazione dai sorgenti

Su un Mac con chip Apple, Xcode e Python 3, apri una sessione grafica dedicata ed esegui il comando dalla cartella principale del progetto.

```sh
bash scripts/build-app.sh
```

Sposta `dist/Lenta.app` in `/Applications` e apri l’app.

[Guida (EN)](../USER-GUIDE.md) · [Guida (RU)](../USER-GUIDE.ru.md) · [Installazione dai sorgenti (EN)](../../CONTRIBUTING.md#build-and-test) · [Privacy (EN)](../../PRIVACY.md) · [Sicurezza (EN)](../../SECURITY.md) · [GPLv3](../../LICENSE)
