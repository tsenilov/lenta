<p align="center"><img src="../../Sources/Lenta/Resources/LentaRibbon.png" width="72" alt=""></p>
<h1 align="center">Lenta</h1>
<p align="center"><strong>随时找回剪贴板里的内容</strong><br>macOS 14+ · 0.5.32 (52) · GPLv3</p>

<p align="center"><a href="../../README.md">English</a> · <a href="../../README.ru.md">Русский</a> · <a href="de.md">Deutsch</a> · <a href="fr.md">Français</a> · <a href="es.md">Español</a> · <a href="it.md">Italiano</a> · <a href="pt-BR.md">Português (Brasil)</a> · <a href="ja.md">日本語</a> · <a href="ko.md">한국어</a> · <strong>简体中文</strong> · <a href="pl.md">Polski</a> · <a href="nl.md">Nederlands</a> · <a href="zh-Hant.md">繁體中文</a> · <a href="tr.md">Türkçe</a> · <a href="id.md">Bahasa Indonesia</a> · <a href="vi.md">Tiếng Việt</a> · <a href="hi.md">हिन्दी</a> · <a href="cs.md">Čeština</a> · <a href="sv.md">Svenska</a> · <a href="da.md">Dansk</a> · <a href="nb.md">Norsk (bokmål)</a> · <a href="kk.md">Қазақша</a></p>

昨天的链接、想引用的一句话、准备发给朋友的图片。Lenta 把复制过的文字、链接、图片和 PDF 排成一张张卡片，放在屏幕底部。

选择<strong>开始记录</strong>，复制一段文字，再按 <kbd>⌃⌘V</kbd> 打开面板。按空格键预览卡片，按 <kbd>⌘1–9</kbd> 粘贴前九张卡片中的一张。如果没有授予辅助功能权限，最后请按 <kbd>⌘V</kbd> 手动粘贴。

[![Lenta · 随时找回剪贴板里的内容](../media/guides/zh-Hans.png)](../media/guides/zh-Hans.png)

[深色模式](../media/en/panel-dark.png) · [紧凑视图](../media/en/panel-compact.png) · [设置](../media/en/settings.png) · [视频 (EN)](../media/en/lenta-screencast.mp4) · [视频 (RU)](../media/ru/lenta-screencast.mp4)

## 把最近七天的链接放在一起

将类型设为链接，时间设为最近七天，然后把筛选条件保存为智能合集。合集会随日期自动更新。你可以查看匹配的卡片数量，也可以在合集中继续搜索，无需更改已保存的规则。

选主题前可以先看预览。首次从“应用程序”文件夹打开 Lenta 时，系统会启用登录时自动启动。你可以在每台 Mac 上单独关闭这项设置。

## 隐私

你可以暂停记录，也可以在卡片菜单中排除来源应用，以后从该应用复制的内容就不会再被记录。默认不排除任何应用。本地历史记录经过加密，无需账号即可使用。如果开启 Mac 之间的加密同步，已保存规则中的搜索词也会同步。在官方签名版本中，打开同步设置，选择**使用 Google 登录**，然后在浏览器中授权访问。现有连接只要授权仍有效，就可以继续使用。如果本地构建的版本无法登录，请下载下方的官方版本。

在所有手动选择的 Google Drive 文件夹中，请核对配对代码，并在两台 Mac 上批准密钥交换。旧版可能会自动发放密钥。预览来自 0.5.30 版。 共享文件夹还需要确认信任。默认的隐藏存储中会自动交换密钥。

## [下载 macOS 版 Lenta](https://github.com/tsenilov/lenta-macos/releases/download/v0.5.32/Lenta-0.5.32-macOS.zip) · [SHA256SUMS](https://github.com/tsenilov/lenta-macos/releases/download/v0.5.32/SHA256SUMS)

解压 ZIP 文件，将 `Lenta.app` 移到“应用程序”文件夹。如果 macOS 阻止启动，请保持系统保护功能开启，并从源代码构建应用。

Lenta 会自动在 GitHub 上检查新版本，无需令牌。选择“**更新**”即可安装。

**设置 → 更新** · 检查更新 · 自动检查

## 从源代码安装

在装有 Xcode 和 Python 3 的 Apple 芯片 Mac 上，使用单独的图形会话，在项目根目录运行以下命令。

```sh
bash scripts/build-app.sh
```

将 `dist/Lenta.app` 移到 `/Applications`，然后打开应用。

[使用指南 (EN)](../USER-GUIDE.md) · [使用指南 (RU)](../USER-GUIDE.ru.md) · [从源代码安装 (EN)](../../CONTRIBUTING.md#build-and-test) · [隐私 (EN)](../../PRIVACY.md) · [安全 (EN)](../../SECURITY.md) · [GPLv3](../../LICENSE)
