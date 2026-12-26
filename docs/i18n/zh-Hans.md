<p align="center"><a href="https://tsenilov.github.io/lenta/"><img src="../../Sources/Lenta/Resources/LentaRibbon.png" width="72" alt=""></a></p>
<h1 align="center">Lenta</h1>
<p align="center" dir="ltr"><a href="../../README.md" lang="en">English</a> · <a href="../../README.ru.md" lang="ru">Русский</a> · <strong>简体中文</strong> · <a href="hi.md" lang="hi">हिन्दी</a> · <a href="es.md" lang="es">Español</a> · <a href="ar.md" lang="ar">العربية</a> · <a href="fr.md" lang="fr">Français</a> · <a href="../LANGUAGES.md">所有语言</a></p>
<p align="center"><strong>搜索剪贴板历史记录</strong><br>随时找回并粘贴复制过的文字、链接、图片和 PDF。无需注册，离线也能用。</p>

<p align="center"><a href="https://github.com/tsenilov/lenta/releases/latest"><strong>下载 Mac 版</strong></a> · <a href="#安装">安装</a> · <a href="https://tsenilov.github.io/lenta/">官网（英文）</a> · <a href="../USER-GUIDE.md">使用指南（英文）</a></p>

<p align="center">免费 · macOS 14 及以上版本 · Apple 芯片和 Intel 处理器 · <a href="https://github.com/tsenilov/lenta/releases/tag/v0.5.45">0.5.45</a> · <a href="../../LICENSE">GPLv3</a></p>

[![Lenta 英文演示，展示如何在剪贴板历史记录中查找并粘贴内容](../media/en/flow.webp)](https://tsenilov.github.io/lenta/#demo)

<p align="center"><a href="https://tsenilov.github.io/lenta/#demo">观看英文演示 · 20 秒</a>　·　<a href="../media/en/lenta-screencast.mp4">英文导览 · 67 秒</a>　·　<a href="../MEDIA.md">更多截图</a></p>

## 安装

1. 在[同一个发布页面](https://github.com/tsenilov/lenta/releases/latest)下载 ZIP 压缩包和 `SHA256SUMS`，存入同一文件夹。在“终端”中进入该文件夹，运行 `shasum -a 256 -c SHA256SUMS`。确认 ZIP 文件的校验结果为 `OK` 后再继续。
2. 解压 ZIP，把 `Lenta.app` 移到“应用程序”文件夹，打开应用并选择**开始记录**。
3. 在 macOS 27.3 或更高版本中，请在 Lenta 设置中选择目标应用，仅授权该应用进行自动粘贴。较早的系统版本使用“辅助功能”权限。也可以选中卡片后按 <kbd>⌘V</kbd> 手动粘贴。

> [!IMPORTANT]
> **首次打开**时请注意，此版本没有 Apple Developer ID 签名，也未经 Apple 公证。如果 macOS 无法验证开发者，请先核对下载文件，确认来源可信。尝试打开后，如果“系统设置 → 隐私与安全性”里出现针对 Lenta 的“仍要打开”选项，可在此确认。若系统提示文件已损坏或含有恶意软件，请停止安装。[Apple 官方说明](https://support.apple.com/zh-cn/102445)

在**设置 → 更新**中选择“检查更新”。有新版本时，选择“更新”。Sparkle 会验证更新包的签名，无需 GitHub 账号。

## 快速上手

刚复制的文字覆盖了之前的链接？按 <kbd>⌃⌘V</kbd>，输入网址的一部分，选中链接后按 <kbd>Return</kbd> 粘贴。

| 操作 | 默认快捷键 |
| --- | --- |
| 打开 Lenta | <kbd>⌃</kbd> <kbd>⌘</kbd> <kbd>V</kbd> |
| 选择卡片 | <kbd>←</kbd> <kbd>→</kbd> |
| 预览完整内容 | <kbd>空格键</kbd> |
| 粘贴所选内容 | <kbd>Return</kbd> |
| 直接粘贴前九张卡片中的一张 | <kbd>⌘</kbd> <kbd>1–9</kbd> |

[![简体中文界面中的剪贴板历史记录](../media/guides/zh-Hans.png)](../media/guides/zh-Hans.png)

## 智能合集

创建名为“车票”的智能合集，将关键词设为“车票”。Lenta 会找出历史记录中匹配的卡片，之后复制的车票也会自动加入。在合集中搜索“波尔图”，就能找到与这座城市相关的车票。

如果想在自动清理后保留某张卡片，请将它固定、加入收藏或移到普通合集中。

[浅色模式](../media/en/porto-history.png) · [深色模式](../media/en/porto-dark.png) · [主题](../media/en/themes.png) · [设置](../media/en/settings.png) · [同步](../media/en/sync.png)

## 隐私与同步

- **本机存储**。历史记录加密保存在这台 Mac 上。你可以随时从菜单栏暂停记录。
- **排除应用**。默认不排除任何应用。以纯文本复制的密码可能会进入历史记录。你可以在**设置 → 隐私**中排除处理敏感信息的应用。
- **多台 Mac**。如需[通过 Google Drive 同步](../USER-GUIDE.md#10-connect-google-drive-and-another-mac)，在**设置 → 同步**中选择“使用 Google 登录”，然后在浏览器中授权。历史记录在上传前会加密。如果想单独配置某台 Mac，请在登录前关闭“所有 Mac 共享设置”。
- **设备配对**。使用默认的隐藏文件夹时，设备会自动交换密钥。如果手动选择文件夹，请核对两台 Mac 上的配对码，并在两台设备上批准密钥交换。使用共享文件夹还需确认你信任该文件夹。

## 相关资源

[隐私说明](../../PRIVACY.md) · [从源代码构建](../../CONTRIBUTING.md#build-and-test) · [支持的语言](../LOCALIZATION.md)

[更新说明](../RELEASE-NOTES.md) · [安全](../../SECURITY.md) · [参与贡献](../../CONTRIBUTING.md) · [许可证](../../LICENSE) · [第三方声明](../../THIRD-PARTY.md)
