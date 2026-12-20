<p align="center"><img src="../../Sources/Lenta/Resources/LentaRibbon.png" width="72" alt=""></p>
<h1 align="center">Lenta</h1>
<p align="center"><strong>Historie schránky vždy po ruce</strong><br>macOS 14+ · 0.5.32 (52) · GPLv3</p>

<p align="center"><a href="../../README.md">English</a> · <a href="../../README.ru.md">Русский</a> · <a href="de.md">Deutsch</a> · <a href="fr.md">Français</a> · <a href="es.md">Español</a> · <a href="it.md">Italiano</a> · <a href="pt-BR.md">Português (Brasil)</a> · <a href="ja.md">日本語</a> · <a href="ko.md">한국어</a> · <a href="zh-Hans.md">简体中文</a> · <a href="pl.md">Polski</a> · <a href="nl.md">Nederlands</a> · <a href="zh-Hant.md">繁體中文</a> · <a href="tr.md">Türkçe</a> · <a href="id.md">Bahasa Indonesia</a> · <a href="vi.md">Tiếng Việt</a> · <a href="hi.md">हिन्दी</a> · <strong>Čeština</strong> · <a href="sv.md">Svenska</a> · <a href="da.md">Dansk</a> · <a href="nb.md">Norsk (bokmål)</a> · <a href="kk.md">Қазақша</a></p>

Včerejší odkaz, věta k citování nebo obrázek do další zprávy. Lenta zobrazuje zkopírované texty, odkazy, obrázky a soubory PDF na kartách u dolního okraje obrazovky.

Zvolte <strong>Spustit záznam</strong> a něco zkopírujte. Panel otevřete zkratkou <kbd>⌃⌘V</kbd>. Mezerníkem si prohlédnete náhled a pomocí <kbd>⌘1–9</kbd> vložíte jednu z prvních devíti karet. Bez oprávnění ke zpřístupnění dokončíte vložení zkratkou <kbd>⌘V</kbd>.

[![Lenta · Historie schránky vždy po ruce](../media/guides/cs.png)](../media/guides/cs.png)

[Tmavý režim](../media/en/panel-dark.png) · [Kompaktní panel](../media/en/panel-compact.png) · [Nastavení](../media/en/settings.png) · [Video (EN)](../media/en/lenta-screencast.mp4) · [Video (RU)](../media/ru/lenta-screencast.mp4)

## Odkazy z posledních sedmi dnů

Vyfiltrujte odkazy za poslední týden a uložte filtry jako **chytrou kolekci**. Její obsah se denně aktualizuje. Přímo v kolekci uvidíte počet výsledků a můžete v ní hledat bez změny uložených pravidel.

Před výběrem si motivy prohlédněte v náhledu. Při prvním otevření ze složky Aplikace se zapne automatické spouštění při přihlášení. Na každém Macu ho můžete vypnout zvlášť.

## Soukromí

Záznam můžete pozastavit nebo v nabídce karty vyloučit zdrojovou aplikaci z dalšího zaznamenávání. Ve výchozím stavu není vyloučena žádná aplikace. Místní historie je šifrovaná a funguje bez účtu. Pokud zapnete šifrovanou synchronizaci mezi Macy, přenesou se i hledané výrazy z uložených pravidel. V oficiální podepsané verzi otevřete nastavení synchronizace, zvolte **Přihlásit se přes Google** a potvrďte přístup v prohlížeči. Stávající připojení s platným oprávněním zůstávají funkční. Pokud místní sestavení neumožňuje přihlášení, stáhněte si oficiální verzi níže.

V každé ručně vybrané složce Disku Google ověřte párovací kódy a schvalte výměnu klíčů na obou Macích. Starší verze mohou klíče vydávat automaticky. Náhledy pocházejí z verze 0.5.30. Sdílené složky navíc vyžadují potvrzení důvěry. Ve výchozím skrytém úložišti je výměna automatická.

## [Stáhnout Lentu pro macOS](https://github.com/tsenilov/lenta-macos/releases/download/v0.5.32/Lenta-0.5.32-macOS.zip) · [SHA256SUMS](https://github.com/tsenilov/lenta-macos/releases/download/v0.5.32/SHA256SUMS)

Rozbalte ZIP a přesuňte `Lenta.app` do složky Aplikace. Pokud macOS spuštění zablokuje, ponechte ochranu zapnutou a sestavte aplikaci ze zdrojového kódu.

Lenta automaticky kontroluje nové verze na GitHubu bez tokenu. Instalaci spustíte volbou **Aktualizovat**.

**Nastavení → Aktualizace** · Zkontrolovat aktualizace · Kontrolovat automaticky

## Instalace ze zdrojového kódu

Na Macu s čipem Apple, Xcode a Pythonem 3 otevřete samostatnou grafickou relaci a v kořenové složce projektu spusťte tento příkaz.

```sh
bash scripts/build-app.sh
```

Přesuňte `dist/Lenta.app` do složky `/Applications` a aplikaci otevřete.

[Příručka (EN)](../USER-GUIDE.md) · [Příručka (RU)](../USER-GUIDE.ru.md) · [Instalace ze zdrojového kódu (EN)](../../CONTRIBUTING.md#build-and-test) · [Soukromí (EN)](../../PRIVACY.md) · [Zabezpečení (EN)](../../SECURITY.md) · [GPLv3](../../LICENSE)
