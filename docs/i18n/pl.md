<p align="center"><a href="https://tsenilov.github.io/lenta/"><img src="../../Sources/Lenta/Resources/LentaRibbon.png" width="72" alt=""></a></p>
<h1 align="center">Lenta</h1>
<p align="center" dir="ltr"><a href="../../README.md" lang="en">English</a> · <a href="../../README.ru.md" lang="ru">Русский</a> · <a href="zh-Hans.md" lang="zh-Hans">简体中文</a> · <a href="hi.md" lang="hi">हिन्दी</a> · <a href="es.md" lang="es">Español</a> · <a href="ar.md" lang="ar">العربية</a> · <a href="fr.md" lang="fr">Français</a> · <a href="../LANGUAGES.md">Wszystkie języki</a></p>
<p align="center"><strong>Historia schowka zawsze pod ręką</strong><br>macOS 14+ · 0.5.45 (65) · GPLv3</p>

Wczorajszy link, zdanie do zacytowania, zdjęcie do kolejnej wiadomości. Lenta układa skopiowane teksty, linki, obrazy i pliki PDF na kartach u dołu ekranu.

Wybierz <strong>Rozpocznij rejestrowanie</strong> i coś skopiuj. Otwórz panel skrótem <kbd>⌃⌘V</kbd>. Spacja wyświetla podgląd, a <kbd>⌘1–9</kbd> wkleja jedną z pierwszych dziewięciu kart. W macOS 27.3 i nowszych wybierz w ustawieniach Lenta aplikacje, w których zezwalasz na automatyczne wklejanie. Bez uprawnień naciśnij na koniec <kbd>⌘V</kbd>.

[![Lenta · Historia schowka zawsze pod ręką](../media/guides/pl.png)](../media/guides/pl.png)

[Tryb ciemny](../media/en/panel-dark.png) · [Widok kompaktowy](../media/en/panel-compact.png) · [Ustawienia](../media/en/settings.png) · [Film (EN)](https://tsenilov.github.io/lenta/#demo) · [Film (RU)](https://tsenilov.github.io/lenta/ru.html#demo)

## Linki z ostatnich siedmiu dni

Wybierz linki i ustaw zakres dat. Zapisz filtry jako **kolekcję inteligentną**. Jej zawartość zmienia się z każdym dniem. Możesz sprawdzić liczbę wyników i przeszukać samą kolekcję bez zmiany zapisanych reguł.

Porównaj motywy w podglądzie. Po pierwszym otwarciu z folderu Aplikacje Lenta włącza automatyczny start po zalogowaniu. Możesz go wyłączyć osobno na każdym Macu.

## Prywatność

Wstrzymaj zapisywanie lub w menu karty wyklucz aplikację źródłową, aby kolejne kopie z niej nie trafiły do historii. Domyślnie lista wykluczeń jest pusta. Historia lokalna jest szyfrowana i działa bez konta. Opcjonalna szyfrowana synchronizacja między Macami obejmuje też wyszukiwane słowa z zapisanych reguł. W oficjalnej podpisanej wersji otwórz ustawienia synchronizacji, wybierz **Zaloguj się przez Google** i przyznaj dostęp w przeglądarce. Istniejące połączenia z ważną autoryzacją nadal działają. Jeśli logowanie w lokalnej kompilacji jest niedostępne, pobierz poniżej oficjalną wersję.

W każdym ręcznie wybranym folderze Dysku Google porównaj kody parowania i zatwierdź wymianę kluczy na obu Macach. Starsze wersje mogą automatycznie udostępniać klucze. Podglądy pochodzą z wersji 0.5.34. Foldery udostępnione wymagają również potwierdzenia zaufania. W domyślnym ukrytym miejscu przechowywania wymiana odbywa się automatycznie.

## [Pobierz Lentę na macOS](https://github.com/tsenilov/lenta/releases/latest)

Pobierz ZIP i `SHA256SUMS` z tego samego wydania. W Terminalu przejdź do folderu z oboma plikami i wykonaj `shasum -a 256 -c SHA256SUMS`. Kontynuuj tylko po uzyskaniu wyniku `OK`.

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
