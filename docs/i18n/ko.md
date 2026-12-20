<p align="center"><img src="../../Sources/Lenta/Resources/LentaRibbon.png" width="72" alt=""></p>
<h1 align="center">Lenta</h1>
<p align="center"><strong>복사한 내용을 다시 꺼내 쓰는 클립보드</strong><br>macOS 14+ · 0.5.32 (52) · GPLv3</p>

<p align="center"><a href="../../README.md">English</a> · <a href="../../README.ru.md">Русский</a> · <a href="de.md">Deutsch</a> · <a href="fr.md">Français</a> · <a href="es.md">Español</a> · <a href="it.md">Italiano</a> · <a href="pt-BR.md">Português (Brasil)</a> · <a href="ja.md">日本語</a> · <strong>한국어</strong> · <a href="zh-Hans.md">简体中文</a> · <a href="pl.md">Polski</a> · <a href="nl.md">Nederlands</a> · <a href="zh-Hant.md">繁體中文</a> · <a href="tr.md">Türkçe</a> · <a href="id.md">Bahasa Indonesia</a> · <a href="vi.md">Tiếng Việt</a> · <a href="hi.md">हिन्दी</a> · <a href="cs.md">Čeština</a> · <a href="sv.md">Svenska</a> · <a href="da.md">Dansk</a> · <a href="nb.md">Norsk (bokmål)</a> · <a href="kk.md">Қазақша</a></p>

어제 복사한 링크, 인용할 문장, 다음 메시지에 넣을 사진을 다시 찾아보세요. Lenta는 복사한 텍스트, 링크, 이미지와 PDF를 화면 아래에 카드로 보여 줍니다.

<strong>기록 시작</strong>을 선택한 뒤 항목을 복사하고 <kbd>⌃⌘V</kbd>로 패널을 여세요. 스페이스 바로 카드를 미리 보고 <kbd>⌘1–9</kbd>로 처음 아홉 장 중 하나를 붙여 넣을 수 있습니다. 손쉬운 사용 권한이 없다면 마지막에 <kbd>⌘V</kbd>를 누르세요.

[![Lenta · 복사한 내용을 다시 꺼내 쓰는 클립보드](../media/guides/ko.png)](../media/guides/ko.png)

[다크 모드](../media/en/panel-dark.png) · [간결한 패널](../media/en/panel-compact.png) · [설정](../media/en/settings.png) · [동영상 (EN)](../media/en/lenta-screencast.mp4) · [동영상 (RU)](../media/ru/lenta-screencast.mp4)

## 지난 7일간 복사한 링크 모아 보기

유형을 링크로, 기간을 지난 7일로 설정하고 필터를 **스마트 컬렉션**으로 저장하세요. 목록이 매일 갱신됩니다. 일치하는 카드 수를 확인하고 저장한 조건을 바꾸지 않고도 컬렉션 안에서 검색할 수 있습니다.

미리 보기로 테마를 비교해 보세요. 응용 프로그램 폴더에서 Lenta를 처음 열면 로그인 시 자동 실행이 켜집니다. Mac마다 따로 끌 수 있습니다.

## 개인정보 보호

기록을 일시 정지하거나 카드 메뉴에서 원본 앱을 제외해 이후 복사한 내용이 기록되지 않도록 할 수 있습니다. 처음에는 제외된 앱이 없습니다. 로컬 기록은 암호화되며 계정 없이 사용할 수 있습니다. Mac 간 암호화 동기화를 켜면 저장한 규칙에 포함된 검색어도 동기화됩니다. 공식 서명된 버전에서 동기화 설정을 열어 **Google 계정으로 로그인**을 선택한 후 브라우저에서 액세스를 허용하세요. 유효한 권한이 있는 기존 연결은 계속 사용할 수 있습니다. 로컬 빌드에서 로그인할 수 없다면 아래의 공식 버전을 다운로드하세요.

Google Drive에서 수동으로 선택한 모든 폴더에서는 페어링 코드를 대조하고 두 Mac 모두에서 키 교환을 승인하세요. 이전 버전은 키를 자동으로 제공할 수 있습니다. 미리보기는 0.5.30 버전에서 촬영되었습니다. 공유 폴더는 신뢰 여부도 확인해야 합니다. 기본 숨김 저장소에서는 키가 자동으로 교환됩니다.

## [macOS용 Lenta 다운로드](https://github.com/tsenilov/lenta-macos/releases/download/v0.5.32/Lenta-0.5.32-macOS.zip) · [SHA256SUMS](https://github.com/tsenilov/lenta-macos/releases/download/v0.5.32/SHA256SUMS)

ZIP 파일의 압축을 풀고 `Lenta.app`을 응용 프로그램 폴더로 옮기세요. macOS에서 실행을 차단하면 보안 설정을 그대로 두고 소스 코드로 앱을 빌드하세요.

Lenta는 토큰 없이 GitHub에서 새 버전을 자동으로 확인합니다. 설치하려면 ‘**업데이트**’를 선택하세요.

**설정 → 업데이트** · 업데이트 확인 · 자동으로 확인

## 소스 코드로 설치하기

Apple Silicon Mac에 Xcode와 Python 3을 설치하고 별도의 GUI 세션에서 프로젝트 루트로 이동한 뒤 다음 명령을 실행하세요.

```sh
bash scripts/build-app.sh
```

`dist/Lenta.app` 파일을 `/Applications` 폴더로 옮긴 뒤 실행하세요.

[사용 설명서 (EN)](../USER-GUIDE.md) · [사용 설명서 (RU)](../USER-GUIDE.ru.md) · [소스 코드로 설치하기 (EN)](../../CONTRIBUTING.md#build-and-test) · [개인정보 보호 (EN)](../../PRIVACY.md) · [보안 (EN)](../../SECURITY.md) · [GPLv3](../../LICENSE)
