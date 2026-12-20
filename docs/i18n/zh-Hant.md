<p align="center"><img src="../../Sources/Lenta/Resources/LentaRibbon.png" width="72" alt=""></p>
<h1 align="center">Lenta</h1>
<p align="center"><strong>隨時找回剪貼簿裡的內容</strong><br>macOS 14+ · 0.5.32 (52) · GPLv3</p>

<p align="center"><a href="../../README.md">English</a> · <a href="../../README.ru.md">Русский</a> · <a href="de.md">Deutsch</a> · <a href="fr.md">Français</a> · <a href="es.md">Español</a> · <a href="it.md">Italiano</a> · <a href="pt-BR.md">Português (Brasil)</a> · <a href="ja.md">日本語</a> · <a href="ko.md">한국어</a> · <a href="zh-Hans.md">简体中文</a> · <a href="pl.md">Polski</a> · <a href="nl.md">Nederlands</a> · <strong>繁體中文</strong> · <a href="tr.md">Türkçe</a> · <a href="id.md">Bahasa Indonesia</a> · <a href="vi.md">Tiếng Việt</a> · <a href="hi.md">हिन्दी</a> · <a href="cs.md">Čeština</a> · <a href="sv.md">Svenska</a> · <a href="da.md">Dansk</a> · <a href="nb.md">Norsk (bokmål)</a> · <a href="kk.md">Қазақша</a></p>

昨天的連結、想引用的一句話、準備傳給朋友的照片。Lenta 會將拷貝過的文字、連結、圖片和 PDF 整理成一張張卡片，排列在螢幕下方。

選取<strong>開始記錄</strong>，拷貝一段文字，再按 <kbd>⌃⌘V</kbd> 開啟面板。按空白鍵預覽卡片，按 <kbd>⌘1–9</kbd> 貼上前九張卡片中的一張。如果尚未允許輔助使用權限，請再按 <kbd>⌘V</kbd> 手動貼上。

[![Lenta · 隨時找回剪貼簿裡的內容](../media/guides/zh-Hant.png)](../media/guides/zh-Hant.png)

[深色模式](../media/en/panel-dark.png) · [精簡檢視](../media/en/panel-compact.png) · [設定](../media/en/settings.png) · [影片 (EN)](../media/en/lenta-screencast.mp4) · [影片 (RU)](../media/ru/lenta-screencast.mp4)

## 集中查看最近七天的連結

將類型設為連結、時間設為最近七天，再把篩選條件儲存為智慧型集合。集合會隨日期自動更新。你可以查看符合條件的卡片數量，也可以在集合內搜尋，無須更改已儲存的規則。

挑選主題前可以先預覽。第一次從「應用程式」檔案夾開啟 Lenta 時，系統會啟用登入時自動開啟的功能。你可以在每台 Mac 上個別關閉。

## 隱私權

你可以暫停記錄，或從卡片選單排除來源 App，之後從該 App 拷貝的內容就不會再被記錄。預設不排除任何 App。本機歷史記錄經過加密，不用帳號也能使用。如果開啟 Mac 之間的加密同步功能，已儲存規則中的搜尋字詞也會同步。在官方簽署版本中，開啟同步設定，選擇**使用 Google 登入**，然後在瀏覽器中授予存取權。現有連線的授權只要仍然有效，就可以繼續使用。如果本機建置的版本無法登入，請下載下方的官方版本。

在所有手動選取的 Google Drive 資料夾中，請核對配對代碼，並在兩台 Mac 上核准金鑰交換。舊版可能會自動發放金鑰。預覽來自 0.5.30 版。 共用資料夾還需要確認信任。預設的隱藏儲存空間中會自動交換金鑰。

## [下載 macOS 版 Lenta](https://github.com/tsenilov/lenta-macos/releases/download/v0.5.32/Lenta-0.5.32-macOS.zip) · [SHA256SUMS](https://github.com/tsenilov/lenta-macos/releases/download/v0.5.32/SHA256SUMS)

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
