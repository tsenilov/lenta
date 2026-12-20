<p align="center"><img src="../../Sources/Lenta/Resources/LentaRibbon.png" width="72" alt=""></p>
<h1 align="center">Lenta</h1>
<p align="center"><strong>コピーしたものを、もう一度手元に</strong><br>macOS 14+ · 0.5.32 (52) · GPLv3</p>

<p align="center"><a href="../../README.md">English</a> · <a href="../../README.ru.md">Русский</a> · <a href="de.md">Deutsch</a> · <a href="fr.md">Français</a> · <a href="es.md">Español</a> · <a href="it.md">Italiano</a> · <a href="pt-BR.md">Português (Brasil)</a> · <strong>日本語</strong> · <a href="ko.md">한국어</a> · <a href="zh-Hans.md">简体中文</a> · <a href="pl.md">Polski</a> · <a href="nl.md">Nederlands</a> · <a href="zh-Hant.md">繁體中文</a> · <a href="tr.md">Türkçe</a> · <a href="id.md">Bahasa Indonesia</a> · <a href="vi.md">Tiếng Việt</a> · <a href="hi.md">हिन्दी</a> · <a href="cs.md">Čeština</a> · <a href="sv.md">Svenska</a> · <a href="da.md">Dansk</a> · <a href="nb.md">Norsk (bokmål)</a> · <a href="kk.md">Қазақша</a></p>

昨日のリンク、引用したい一文、次のメッセージに添える画像。Lenta はコピーしたテキスト、リンク、画像、PDF を画面下のパネルにカードとして並べます。

<strong>記録を開始</strong>を選んで何かをコピーし、<kbd>⌃⌘V</kbd> でパネルを開きます。スペースキーでプレビューを表示し、<kbd>⌘1–9</kbd> で先頭の 9 枚から 1 枚を選んでペーストできます。アクセシビリティの許可がない場合は、最後に <kbd>⌘V</kbd> を押します。

[![Lenta · コピーしたものを、もう一度手元に](../media/guides/ja.png)](../media/guides/ja.png)

[ダークモード](../media/en/panel-dark.png) · [コンパクト表示](../media/en/panel-compact.png) · [設定](../media/en/settings.png) · [動画 (EN)](../media/en/lenta-screencast.mp4) · [動画 (RU)](../media/ru/lenta-screencast.mp4)

## 過去 7 日間のリンクをまとめる

種類をリンク、期間を過去 7 日間に絞り、条件をスマートコレクションとして保存します。内容は日々更新されます。該当件数を確認したり、保存した条件を変えずにコレクション内を検索したりできます。

テーマはプレビューで見比べてから選べます。「アプリケーション」フォルダから初めて開くと、ログイン時の自動起動が有効になります。Mac ごとにオフにできます。

## プライバシー

記録はいつでも一時停止できます。カードのメニューでコピー元のアプリを除外すると、以後そのアプリからのコピーは記録されません。初期状態では除外対象はありません。履歴は Mac 上で暗号化され、アカウントなしで使えます。Mac 間の暗号化同期を有効にすると、保存した条件の検索語も同期されます。公式の署名済みバージョンでは、同期設定を開き、**Google でログイン**を選び、ブラウザでアクセスを許可します。有効な認証情報がある既存の接続はそのまま利用できます。ローカルビルドでログインできない場合は、下の公式リリースをダウンロードしてください。

Google ドライブで手動選択したすべてのフォルダでは、ペアリングコードを照合し、両方の Mac で鍵の交換を承認してください。以前のバージョンでは鍵が自動的に付与されることがあります。プレビューはバージョン 0.5.30 のものです。 共有フォルダでは信頼できるフォルダであることの確認も必要です。既定の非表示ストレージでは交換は自動で行われます。

## [macOS 版 Lenta をダウンロード](https://github.com/tsenilov/lenta-macos/releases/download/v0.5.32/Lenta-0.5.32-macOS.zip) · [SHA256SUMS](https://github.com/tsenilov/lenta-macos/releases/download/v0.5.32/SHA256SUMS)

ZIP ファイルを展開し、`Lenta.app` を「アプリケーション」に移動します。macOS が起動をブロックした場合は、保護機能を有効にしたままソースコードからビルドしてください。

Lenta はトークンを使わずに GitHub で新しいバージョンを自動確認します。インストールするには「**更新**」を選びます。

**設定 → アップデート** · アップデートを確認 · 自動で確認

## ソースコードからインストール

Apple シリコン搭載の Mac に Xcode と Python 3 を用意し、専用の GUI セッションでプロジェクトのルートから次のコマンドを実行します。

```sh
bash scripts/build-app.sh
```

`dist/Lenta.app` を `/Applications` に移動して開きます。

[使い方 (EN)](../USER-GUIDE.md) · [使い方 (RU)](../USER-GUIDE.ru.md) · [ソースコードからインストール (EN)](../../CONTRIBUTING.md#build-and-test) · [プライバシー (EN)](../../PRIVACY.md) · [セキュリティ (EN)](../../SECURITY.md) · [GPLv3](../../LICENSE)
