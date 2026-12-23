<p align="center"><a href="https://tsenilov.github.io/lenta/"><img src="../../Sources/Lenta/Resources/LentaRibbon.png" width="72" alt=""></a></p>
<h1 align="center">Lenta</h1>
<p align="center" dir="ltr"><a href="../../README.md" lang="en">English</a> · <a href="../../README.ru.md" lang="ru">Русский</a> · <a href="zh-Hans.md" lang="zh-Hans">简体中文</a> · <a href="hi.md" lang="hi">हिन्दी</a> · <a href="es.md" lang="es">Español</a> · <a href="ar.md" lang="ar">العربية</a> · <a href="fr.md" lang="fr">Français</a> · <a href="../LANGUAGES.md">すべての言語</a></p>
<p align="center"><strong>コピーしたものを、もう一度手元に</strong><br>macOS 14+ · 0.5.43 (63) · GPLv3</p>

昨日のリンク、引用したい一文、次のメッセージに添える画像。Lenta はコピーしたテキスト、リンク、画像、PDF を画面下のパネルにカードとして並べます。

<strong>記録を開始</strong>を選んで何かをコピーし、<kbd>⌃⌘V</kbd> でパネルを開きます。スペースキーでプレビューを表示し、<kbd>⌘1–9</kbd> で先頭の 9 枚から 1 枚を選んでペーストできます。macOS 27.3 以降では、Lenta の設定で自動ペーストを許可する対象アプリを選択します。許可がない場合は、最後に <kbd>⌘V</kbd> を押します。

[![Lenta · コピーしたものを、もう一度手元に](../media/guides/ja.png)](../media/guides/ja.png)

[ダークモード](../media/en/panel-dark.png) · [コンパクト表示](../media/en/panel-compact.png) · [設定](../media/en/settings.png) · [動画 (EN)](https://tsenilov.github.io/lenta/#demo) · [動画 (RU)](https://tsenilov.github.io/lenta/ru.html#demo)

## 過去 7 日間のリンクをまとめる

種類をリンク、期間を過去 7 日間に絞り、条件をスマートコレクションとして保存します。内容は日々更新されます。該当件数を確認したり、保存した条件を変えずにコレクション内を検索したりできます。

テーマはプレビューで見比べてから選べます。「アプリケーション」フォルダから初めて開くと、ログイン時の自動起動が有効になります。Mac ごとにオフにできます。

## プライバシー

記録はいつでも一時停止できます。カードのメニューでコピー元のアプリを除外すると、以後そのアプリからのコピーは記録されません。初期状態では除外対象はありません。履歴は Mac 上で暗号化され、アカウントなしで使えます。Mac 間の暗号化同期を有効にすると、保存した条件の検索語も同期されます。公式の署名済みバージョンでは、同期設定を開き、**Google でログイン**を選び、ブラウザでアクセスを許可します。有効な認証情報がある既存の接続はそのまま利用できます。ローカルビルドでログインできない場合は、下の公式リリースをダウンロードしてください。

Google ドライブで手動選択したすべてのフォルダでは、ペアリングコードを照合し、両方の Mac で鍵の交換を承認してください。以前のバージョンでは鍵が自動的に付与されることがあります。プレビューはバージョン 0.5.34 のものです。 共有フォルダでは信頼できるフォルダであることの確認も必要です。既定の非表示ストレージでは交換は自動で行われます。

## [macOS 版 Lenta をダウンロード](https://github.com/tsenilov/lenta/releases/latest)

同じリリースから ZIP と `SHA256SUMS` をダウンロードします。ターミナルで両方のファイルを保存したフォルダに移動し、`shasum -a 256 -c SHA256SUMS` を実行します。`OK` と表示された場合のみ続行してください。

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
