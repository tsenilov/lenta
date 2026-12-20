<p align="center"><img src="../../Sources/Lenta/Resources/LentaRibbon.png" width="72" alt=""></p>
<h1 align="center">Lenta</h1>
<p align="center"><strong>Lịch sử bảng nhớ tạm ngay trong tầm tay</strong><br>macOS 14+ · 0.5.32 (52) · GPLv3</p>

<p align="center"><a href="../../README.md">English</a> · <a href="../../README.ru.md">Русский</a> · <a href="de.md">Deutsch</a> · <a href="fr.md">Français</a> · <a href="es.md">Español</a> · <a href="it.md">Italiano</a> · <a href="pt-BR.md">Português (Brasil)</a> · <a href="ja.md">日本語</a> · <a href="ko.md">한국어</a> · <a href="zh-Hans.md">简体中文</a> · <a href="pl.md">Polski</a> · <a href="nl.md">Nederlands</a> · <a href="zh-Hant.md">繁體中文</a> · <a href="tr.md">Türkçe</a> · <a href="id.md">Bahasa Indonesia</a> · <strong>Tiếng Việt</strong> · <a href="hi.md">हिन्दी</a> · <a href="cs.md">Čeština</a> · <a href="sv.md">Svenska</a> · <a href="da.md">Dansk</a> · <a href="nb.md">Norsk (bokmål)</a> · <a href="kk.md">Қазақша</a></p>

Đường liên kết bạn sao chép hôm qua, câu văn cần trích dẫn hay hình ảnh cho tin nhắn tiếp theo. Lenta hiển thị văn bản, liên kết, hình ảnh và tệp PDF đã sao chép dưới dạng các thẻ ở cuối màn hình.

Chọn <strong>Bắt đầu ghi</strong> rồi sao chép một nội dung. Nhấn <kbd>⌃⌘V</kbd> để mở bảng. Dùng phím cách để xem trước hoặc <kbd>⌘1–9</kbd> để dán một trong chín thẻ đầu tiên. Nếu chưa cấp quyền Trợ năng, hãy nhấn thêm <kbd>⌘V</kbd> để dán.

[![Lenta · Lịch sử bảng nhớ tạm ngay trong tầm tay](../media/guides/vi.png)](../media/guides/vi.png)

[Chế độ tối](../media/en/panel-dark.png) · [Bảng thu gọn](../media/en/panel-compact.png) · [Cài đặt](../media/en/settings.png) · [Video (EN)](../media/en/lenta-screencast.mp4) · [Video (RU)](../media/ru/lenta-screencast.mp4)

## Tìm lại liên kết trong bảy ngày qua

Lọc theo loại liên kết và khoảng thời gian bảy ngày gần nhất. Lưu các bộ lọc thành **bộ sưu tập thông minh**. Danh sách tự cập nhật hằng ngày. Bạn có thể xem số kết quả và tìm kiếm trong bộ sưu tập mà vẫn giữ nguyên quy tắc đã lưu.

Xem trước các chủ đề để chọn giao diện phù hợp. Lần đầu mở Lenta từ thư mục Ứng dụng, tính năng tự khởi động khi đăng nhập sẽ được bật. Bạn có thể tắt riêng trên từng máy Mac.

## Quyền riêng tư

Bạn có thể tạm dừng ghi hoặc loại trừ ứng dụng nguồn từ menu của thẻ để các lần sao chép sau từ ứng dụng đó không được ghi lại. Ban đầu, danh sách loại trừ để trống. Lịch sử cục bộ được mã hóa và dùng được mà không cần tài khoản. Nếu bật đồng bộ hóa có mã hóa giữa các máy Mac, từ khóa tìm kiếm trong quy tắc đã lưu cũng sẽ được đồng bộ. Trong bản phát hành chính thức đã ký, hãy mở phần cài đặt đồng bộ, chọn **Đăng nhập bằng Google** và cấp quyền truy cập trong trình duyệt. Các kết nối hiện có với quyền hợp lệ sẽ tiếp tục hoạt động. Nếu không thể đăng nhập trong bản dựng cục bộ, hãy tải bản chính thức bên dưới.

Trong mọi thư mục Google Drive được chọn thủ công, hãy đối chiếu mã ghép nối và phê duyệt trao đổi khóa trên cả hai máy Mac. Các phiên bản cũ có thể cấp khóa tự động. Bản xem trước được lấy từ phiên bản 0.5.30. Thư mục dùng chung cũng yêu cầu xác nhận tin cậy. Trong bộ nhớ ẩn mặc định, việc trao đổi diễn ra tự động.

## [Tải Lenta cho macOS](https://github.com/tsenilov/lenta-macos/releases/download/v0.5.32/Lenta-0.5.32-macOS.zip) · [SHA256SUMS](https://github.com/tsenilov/lenta-macos/releases/download/v0.5.32/SHA256SUMS)

Giải nén tệp ZIP và chuyển `Lenta.app` vào thư mục Ứng dụng. Nếu macOS chặn ứng dụng, hãy giữ nguyên các tính năng bảo vệ và biên dịch ứng dụng từ mã nguồn.

Lenta tự động kiểm tra phiên bản mới trên GitHub mà không cần mã truy cập. Chọn **Cập nhật** để cài đặt.

**Cài đặt → Bản cập nhật** · Kiểm tra cập nhật · Kiểm tra tự động

## Cài đặt từ mã nguồn

Trên máy Mac dùng chip Apple có cài Xcode và Python 3, hãy mở một phiên đồ họa riêng rồi chạy lệnh này từ thư mục gốc của dự án.

```sh
bash scripts/build-app.sh
```

Chuyển `dist/Lenta.app` vào `/Applications` rồi mở ứng dụng.

[Hướng dẫn (EN)](../USER-GUIDE.md) · [Hướng dẫn (RU)](../USER-GUIDE.ru.md) · [Cài đặt từ mã nguồn (EN)](../../CONTRIBUTING.md#build-and-test) · [Quyền riêng tư (EN)](../../PRIVACY.md) · [Bảo mật (EN)](../../SECURITY.md) · [GPLv3](../../LICENSE)
