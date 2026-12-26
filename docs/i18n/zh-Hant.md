<p align="center"><a href="https://tsenilov.github.io/lenta/"><img src="../../Sources/Lenta/Resources/LentaRibbon.png" width="72" alt=""></a></p>
<h1 align="center">Lenta</h1>
<p align="center" dir="ltr"><a href="../../README.md" lang="en">English</a> · <a href="../../README.ru.md" lang="ru">Русский</a> · <a href="zh-Hans.md" lang="zh-Hans">简体中文</a> · <a href="hi.md" lang="hi">हिन्दी</a> · <a href="es.md" lang="es">Español</a> · <a href="ar.md" lang="ar">العربية</a> · <a href="fr.md" lang="fr">Français</a> · <a href="../LANGUAGES.md">所有語言</a></p>
<p align="center"><strong>隨時找回剪貼簿裡的內容</strong><br>macOS 14+ · 0.5.45 (65) · GPLv3</p>

昨天的連結、想引用的一句話、準備傳給朋友的照片。Lenta 會將拷貝過的文字、連結、圖片和 PDF 整理成一張張卡片，排列在螢幕下方。

選取<strong>開始記錄</strong>，拷貝一段文字，再按 <kbd>⌃⌘V</kbd> 開啟面板。按空白鍵預覽卡片，按 <kbd>⌘1–9</kbd> 貼上前九張卡片中的一張。在 macOS 27.3 或更新版本中，請在 Lenta 設定中選擇允許自動貼上的目標 App。如未授權，請再按 <kbd>⌘V</kbd> 手動貼上。

[![Lenta · 隨時找回剪貼簿裡的內容](../media/guides/zh-Hant.png)](../media/guides/zh-Hant.png)

[深色模式](../media/en/panel-dark.png) · [精簡檢視](../media/en/panel-compact.png) · [設定](../media/en/settings.png) · [影片 (EN)](https://tsenilov.github.io/lenta/#demo) · [影片 (RU)](https://tsenilov.github.io/lenta/ru.html#demo)

## 集中查看最近七天的連結

將類型設為連結、時間設為最近七天，再把篩選條件儲存為智慧型集合。集合會隨日期自動更新。你可以查看符合條件的卡片數量，也可以在集合內搜尋，無須更改已儲存的規則。

挑選主題前可以先預覽。第一次從「應用程式」檔案夾開啟 Lenta 時，系統會啟用登入時自動開啟的功能。你可以在每台 Mac 上個別關閉。

## 隱私權

你可以暫停記錄，或從卡片選單排除來源 App，之後從該 App 拷貝的內容就不會再被記錄。預設不排除任何 App。本機歷史記錄經過加密，不用帳號也能使用。如果開啟 Mac 之間的加密同步功能，已儲存規則中的搜尋字詞也會同步。在官方簽署版本中，開啟同步設定，選擇**使用 Google 登入**，然後在瀏覽器中授予存取權。現有連線的授權只要仍然有效，就可以繼續使用。如果本機建置的版本無法登入，請下載下方的官方版本。

在所有手動選取的 Google Drive 資料夾中，請核對配對代碼，並在兩台 Mac 上核准金鑰交換。舊版可能會自動發放金鑰。預覽來自 0.5.34 版。 共用資料夾還需要確認信任。預設的隱藏儲存空間中會自動交換金鑰。

## [下載 macOS 版 Lenta](https://github.com/tsenilov/lenta/releases/latest)

從同一個版本下載 ZIP 和 `SHA256SUMS`。在「終端機」切換到存放這兩個檔案的資料夾，執行 `shasum -a 256 -c SHA256SUMS`。只有在結果為 `OK` 時才繼續。

解壓縮 ZIP 檔案，將 `Lenta.app` 移到「應用程式」檔案夾。如果 macOS 阻止開啟，請保持系統防護功能開啟，並從原始碼建置應用程式。

Lenta 會自動在 GitHub 上檢查新版本，無須權杖。選擇「**更新**」即可安裝。

**設定 → 更新** · 檢查更新 · 自動檢查

## 從原始碼安裝

在配備 Apple 晶片並已安裝 Xcode 和 Python 3 的 Mac 上，使用獨立的圖形介面工作階段，從專案根目錄執行以下指令。

```sh
bash scripts/build-app.sh
```

將 `dist/Lenta.app` 移到 `/Applications`，然後開啟應用程式。

[使用指南 (EN)](../USER-GUIDE.md) · [使用指南 (RU)](../USER-GUIDE.ru.md) · [從原始碼安裝 (EN)](../../CONTRIBUTING.md#build-and-test) · [隱私權 (EN)](../../PRIVACY.md) · [安全性 (EN)](../../SECURITY.md) · [GPLv3](../../LICENSE)
