<p align="center"><img src="../../Sources/Lenta/Resources/LentaRibbon.png" width="72" alt=""></p>
<h1 align="center">Lenta</h1>
<p align="center"><strong>Historia schowka zawsze pod ręką</strong><br>macOS 14+ · 0.5.32 (52) · GPLv3</p>

<p align="center"><a href="../../README.md">English</a> · <a href="../../README.ru.md">Русский</a> · <a href="de.md">Deutsch</a> · <a href="fr.md">Français</a> · <a href="es.md">Español</a> · <a href="it.md">Italiano</a> · <a href="pt-BR.md">Português (Brasil)</a> · <a href="ja.md">日本語</a> · <a href="ko.md">한국어</a> · <a href="zh-Hans.md">简体中文</a> · <strong>Polski</strong> · <a href="nl.md">Nederlands</a> · <a href="zh-Hant.md">繁體中文</a> · <a href="tr.md">Türkçe</a> · <a href="id.md">Bahasa Indonesia</a> · <a href="vi.md">Tiếng Việt</a> · <a href="hi.md">हिन्दी</a> · <a href="cs.md">Čeština</a> · <a href="sv.md">Svenska</a> · <a href="da.md">Dansk</a> · <a href="nb.md">Norsk (bokmål)</a> · <a href="kk.md">Қазақша</a></p>

Wczorajszy link, zdanie do zacytowania, zdjęcie do kolejnej wiadomości. Lenta układa skopiowane teksty, linki, obrazy i pliki PDF na kartach u dołu ekranu.

Wybierz <strong>Rozpocznij rejestrowanie</strong> i coś skopiuj. Otwórz panel skrótem <kbd>⌃⌘V</kbd>. Spacja wyświetla podgląd, a <kbd>⌘1–9</kbd> wkleja jedną z pierwszych dziewięciu kart. Jeśli aplikacja nie ma uprawnień dostępności, na koniec naciśnij <kbd>⌘V</kbd>.

[![Lenta · Historia schowka zawsze pod ręką](../media/guides/pl.png)](../media/guides/pl.png)

[Tryb ciemny](../media/en/panel-dark.png) · [Widok kompaktowy](../media/en/panel-compact.png) · [Ustawienia](../media/en/settings.png) · [Film (EN)](../media/en/lenta-screencast.mp4) · [Film (RU)](../media/ru/lenta-screencast.mp4)

## Linki z ostatnich siedmiu dni

Wybierz linki i ustaw zakres dat. Zapisz filtry jako **kolekcję inteligentną**. Jej zawartość zmienia się z każdym dniem. Możesz sprawdzić liczbę wyników i przeszukać samą kolekcję bez zmiany zapisanych reguł.

Porównaj motywy w podglądzie. Po pierwszym otwarciu z folderu Aplikacje Lenta włącza automatyczny start po zalogowaniu. Możesz go wyłączyć osobno na każdym Macu.

## Prywatność

Wstrzymaj zapisywanie lub w menu karty wyklucz aplikację źródłową, aby kolejne kopie z niej nie trafiły do historii. Domyślnie lista wykluczeń jest pusta. Historia lokalna jest szyfrowana i działa bez konta. Opcjonalna szyfrowana synchronizacja między Macami obejmuje też wyszukiwane słowa z zapisanych reguł. W oficjalnej podpisanej wersji otwórz ustawienia synchronizacji, wybierz **Zaloguj się przez Google** i przyznaj dostęp w przeglądarce. Istniejące połączenia z ważną autoryzacją nadal działają. Jeśli logowanie w lokalnej kompilacji jest niedostępne, pobierz poniżej oficjalną wersję.

W każdym ręcznie wybranym folderze Dysku Google porównaj kody parowania i zatwierdź wymianę kluczy na obu Macach. Starsze wersje mogą automatycznie udostępniać klucze. Podglądy pochodzą z wersji 0.5.30. Foldery udostępnione wymagają również potwierdzenia zaufania. W domyślnym ukrytym miejscu przechowywania wymiana odbywa się automatycznie.

## [Pobierz Lentę na macOS](https://github.com/tsenilov/lenta-macos/releases/download/v0.5.32/Lenta-0.5.32-macOS.zip) · [SHA256SUMS](https://github.com/tsenilov/lenta-macos/releases/download/v0.5.32/SHA256SUMS)

Rozpakuj plik ZIP i przenieś `Lenta.app` do folderu Aplikacje. Jeśli macOS blokuje uruchomienie, pozostaw zabezpieczenia włączone i zbuduj aplikację z kodu źródłowego.

Lenta automatycznie sprawdza dostępność nowych wersji w serwisie GitHub bez tokenu. Aby zainstalować nową wersję, wybierz **Uaktualnij**.

**Ustawienia → Uaktualnienia** · Sprawdź aktualizacje · Sprawdzaj automatycznie

## Instalacja z kodu źródłowego

Na Macu z układem Apple, Xcode i Pythonem 3 otwórz osobną sesję graficzną i uruchom polecenie w głównym katalogu projektu.

```sh
bash scripts/build-app.sh
```

Przenieś `dist/Lenta.app` do folderu `/Applications` i otwórz aplikację.

[Podręcznik (EN)](../USER-GUIDE.md) · [Podręcznik (RU)](../USER-GUIDE.ru.md) · [Instalacja z kodu źródłowego (EN)](../../CONTRIBUTING.md#build-and-test) · [Prywatność (EN)](../../PRIVACY.md) · [Bezpieczeństwo (EN)](../../SECURITY.md) · [GPLv3](../../LICENSE)
