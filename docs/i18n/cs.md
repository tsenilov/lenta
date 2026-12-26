<p align="center"><a href="https://tsenilov.github.io/lenta/"><img src="../../Sources/Lenta/Resources/LentaRibbon.png" width="72" alt=""></a></p>
<h1 align="center">Lenta</h1>
<p align="center" dir="ltr"><a href="../../README.md" lang="en">English</a> · <a href="../../README.ru.md" lang="ru">Русский</a> · <a href="zh-Hans.md" lang="zh-Hans">简体中文</a> · <a href="hi.md" lang="hi">हिन्दी</a> · <a href="es.md" lang="es">Español</a> · <a href="ar.md" lang="ar">العربية</a> · <a href="fr.md" lang="fr">Français</a> · <a href="../LANGUAGES.md">Všechny jazyky</a></p>
<p align="center"><strong>Historie schránky vždy po ruce</strong><br>macOS 14+ · 0.5.46 (66) · GPLv3</p>

Včerejší odkaz, věta k citování nebo obrázek do další zprávy. Lenta zobrazuje zkopírované texty, odkazy, obrázky a soubory PDF na kartách u dolního okraje obrazovky.

Zvolte <strong>Spustit záznam</strong> a něco zkopírujte. Panel otevřete zkratkou <kbd>⌃⌘V</kbd>. Mezerníkem si prohlédnete náhled a pomocí <kbd>⌘1–9</kbd> vložíte jednu z prvních devíti karet. V macOS 27.3 a novějším povolte automatické vkládání pouze pro vybrané cílové aplikace v nastavení Lenta. Bez tohoto oprávnění dokončíte vložení zkratkou <kbd>⌘V</kbd>.

[![Lenta · Historie schránky vždy po ruce](../media/guides/cs.png)](../media/guides/cs.png)

[Tmavý režim](../media/en/panel-dark.png) · [Kompaktní panel](../media/en/panel-compact.png) · [Nastavení](../media/en/settings.png) · [Video (EN)](https://tsenilov.github.io/lenta/#demo) · [Video (RU)](https://tsenilov.github.io/lenta/ru.html#demo)

## Odkazy z posledních sedmi dnů

Vyfiltrujte odkazy za poslední týden a uložte filtry jako **chytrou kolekci**. Její obsah se denně aktualizuje. Přímo v kolekci uvidíte počet výsledků a můžete v ní hledat bez změny uložených pravidel.

Před výběrem si motivy prohlédněte v náhledu. Při prvním otevření ze složky Aplikace se zapne automatické spouštění při přihlášení. Na každém Macu ho můžete vypnout zvlášť.

## Soukromí

Záznam můžete pozastavit nebo v nabídce karty vyloučit zdrojovou aplikaci z dalšího zaznamenávání. Ve výchozím stavu není vyloučena žádná aplikace. Místní historie je šifrovaná a funguje bez účtu. Pokud zapnete šifrovanou synchronizaci mezi Macy, přenesou se i hledané výrazy z uložených pravidel. V oficiální podepsané verzi otevřete nastavení synchronizace, zvolte **Přihlásit se přes Google** a potvrďte přístup v prohlížeči. Stávající připojení s platným oprávněním zůstávají funkční. Pokud místní sestavení neumožňuje přihlášení, stáhněte si oficiální verzi níže.

V každé ručně vybrané složce Disku Google ověřte párovací kódy a schvalte výměnu klíčů na obou Macích. Starší verze mohou klíče vydávat automaticky. Náhledy pocházejí z verze 0.5.34. Sdílené složky navíc vyžadují potvrzení důvěry. Ve výchozím skrytém úložišti je výměna automatická.

## [Stáhnout Lentu pro macOS](https://github.com/tsenilov/lenta/releases/latest)

Stáhněte ZIP a `SHA256SUMS` ze stejného vydání. Ve složce s oběma soubory spusťte v Terminálu `shasum -a 256 -c SHA256SUMS`. Pokračujte pouze při výsledku `OK`.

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
