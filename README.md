# PineShield DNS — Lọc quảng cáo & tracker cho iOS 18–27

**PineShield DNS** giúp bạn lọc tên miền quảng cáo và theo dõi bên thứ 3 trên iPhone chạy **iOS 18, iOS 26, iOS 27** bằng cơ chế **Encrypted DNS (DoH)** chính thống của Apple.

> **Điểm mạnh nhất cho người mới:** Bạn chỉ có máy Windows, chưa có Mac và chưa có chứng chỉ Apple Developer trả phí vẫn dùng được ngay bằng cách mở trang web trên **Safari iPhone → bấm 1 chạm tải hồ sơ DNS → Cài đặt & Tin cậy là xong**, hoàn toàn không bị thu hồi sau 7 ngày!

---

## Phần 1: Dùng ngay trong 5 phút (Miễn phí, 1 chạm trên Safari, không cần chứng chỉ Apple)

### Bước 1: Đưa dự án lên GitHub và bật GitHub Pages
1. Repository GitHub của dự án:
   `https://github.com/minhduonggold168-stack/pinedramaios.git`
2. Đẩy toàn bộ mã nguồn trong thư mục này lên nhánh `main`:
   ```bash
   git init -b main
   git add -A
   git commit -m "Initial commit: PineShield DNS for iOS 18-27"
   git remote add origin https://github.com/minhduonggold168-stack/pinedramaios.git
   git push -u origin main
   ```
3. Trên GitHub, mở [Settings → Pages](https://github.com/minhduonggold168-stack/pinedramaios/settings/pages) → tại mục **Build and deployment → Source** chọn **GitHub Actions**.
4. Chờ workflow **Deploy GitHub Pages** chạy xong (khoảng 30 giây), trang web tải app & cài 1 chạm của bạn sẽ hoạt động tại:
   - Trang web cài 1 chạm: `https://minhduonggold168-stack.github.io/pinedramaios/`
   - Kho tải trực tiếp file `.ipa` & `.mobileconfig` mới nhất: `https://github.com/minhduonggold168-stack/pinedramaios/releases/latest`

### Bước 2: Mở link trên iPhone và cài chỉ với 1 chạm
1. Mở đúng đường link trên bằng **Safari** trên iPhone (không dùng trình duyệt trong Zalo/Messenger/TikTok).
2. Bấm nút **Cài đặt ngay cho iOS 18–27 — 1 chạm, miễn phí** → chọn **Cho phép (Allow)**.
3. Mở **Cài đặt (Settings)** trên iPhone → bấm vào dòng **Đã tải về hồ sơ** (hoặc vào *Cài đặt chung → VPN, DNS & Quản lý thiết bị*).
4. Bấm **Cài đặt (Install)** → nhập mật mã iPhone → **Xong**.

Bạn có thể bật, chuyển đổi hoặc gỡ hồ sơ bất kỳ lúc nào tại **Cài đặt → Cài đặt chung → VPN, DNS & Quản lý thiết bị → DNS**.

---

## Phần 2: Tùy chọn nâng cao — Bộ lọc tối ưu riêng cho PineDrama (Cloudflare Worker miễn phí)

Hồ sơ mặc định ở Phần 1 dùng AdGuard DNS / Mullvad DNS (đủ dùng ngay lập tức). Nếu bạn muốn tự kiểm soát 100% danh sách chặn riêng trong thư mục [`rules/`](rules/):

1. Đăng ký tài khoản miễn phí tại [Cloudflare](https://dash.cloudflare.com/) (gói Free cho 100.000 truy vấn DNS/ngày).
2. Tạo API Token có quyền **Edit Cloudflare Workers** và lấy **Account ID**.
3. Vào GitHub Repo → **Settings → Secrets and variables → Actions**, thêm:
   - `CLOUDFLARE_API_TOKEN`
   - `CLOUDFLARE_ACCOUNT_ID`
4. Chạy workflow **Deploy Cloudflare Worker** trên tab **Actions** để deploy [`worker/`](worker/).
5. Mở link `https://pineshield-doh.<ten-worker>.workers.dev` bằng **Safari** trên iPhone (hoặc dán vào mục 3 trên trang GitHub Pages của bạn) để cài hồ sơ **Tiêu chuẩn** hoặc **Nghiêm ngặt**.

---

## Phần 3: Kho Video 100 GB siêu tốc (`vault-worker/`) — Cloudflare Workers + R2 (Online 24/7)

Thư mục [`vault-worker/`](vault-worker/) là web tải lên & phát lại video chuyên biệt, tối ưu hơn Google Drive cho video cá nhân:
- **Chia mảnh song song 8 MB (`Multipart Upload` 4–6 luồng)** với nút tạm dừng/tiếp tục và tự nối lại khi rớt mạng.
- **Tua video tức thì (`HTTP Range 206 Partial Content`)**, không phải chờ chuyển mã hay hàng đợi xử lý.
- **Hạn mức cứng 100 GB** (kiểm tra trước khi upload, hiển thị phần trăm sử dụng và dung lượng còn lại).
- **Chi phí Cloudflare R2:** Miễn phí **10 GB đầu**, **\$0 phí băng thông xem lại**, nếu dùng đủ **100 GB** chỉ tốn khoảng **\$1.35/tháng**.

### Cách bật PineVault 100 GB qua GitHub Actions:
1. Đăng nhập [Cloudflare Dashboard](https://dash.cloudflare.com/) → bật dịch vụ **R2** (gói Free có sẵn 10 GB đầu).
2. Vào GitHub Repo → **Settings → Secrets and variables → Actions**, thêm:
   - `CLOUDFLARE_API_TOKEN` (quyền *Edit Cloudflare Workers* + *R2 Storage Edit*)
   - `CLOUDFLARE_ACCOUNT_ID`
   - *(Tùy chọn)* `VAULT_ACCESS_KEY`: mật khẩu khóa quyền upload video của riêng bạn.
3. Chạy workflow **Deploy PineVault 100 GB (Workers + R2)** trên tab **Actions** để deploy.
4. Mở link `https://pinevault-100gb.<ten-tai-khoan>.workers.dev` trên trình duyệt hoặc dán vào **Tab 1 (Kho 100GB)** trong app iOS!

---

## Phần 4: App iOS 3 trong 1 & Ký `.ipa` khi có chứng chỉ Apple Developer

Thư mục [`ios/`](ios/) chứa ứng dụng SwiftUI native (target `iOS 18.0+`, hỗ trợ trọn iOS 18, 26, 27) gồm 3 tab:
1. **Kho 100GB:** Upload video trực tiếp từ Ảnh iPhone, phát bằng `AVPlayer` giải mã phần cứng của Apple (cực mát máy, tiết kiệm pin, hỗ trợ PiP, phát nền và chế độ lướt dọc 0% quảng cáo).
2. **YouTube Lite:** Giao diện tìm kiếm/yêu thích/lịch sử viết 100% bằng SwiftUI native để giảm tải RAM/CPU; bạn có thể **dán thẳng link `youtube.com` / `youtu.be` để xem ngay không cần API Key**, hoặc thêm miễn phí **YouTube Data API v3 Key** (10.000 đơn vị/ngày) để tìm kiếm trong app. Trình phát dùng khung nhúng tối giản `youtube-nocookie.com` kết hợp `WKContentRuleListStore` và giải phóng WebView ngay khi đóng.
3. **Lọc DNS:** Bật/tắt `NEPacketTunnelProvider` chặn tên miền quảng cáo/tracker trên hệ thống.

Workflow [`.github/workflows/ios-build.yml`](.github/workflows/ios-build.yml) chạy trên `macos-latest`:
- **Khi chưa nạp chứng chỉ:** GitHub Actions vẫn build và đăng `PineShield-unsigned.ipa` lên Releases (cần sideload qua Sideloadly/AltStore hoặc ký thủ công mới cài được lên iPhone).
- **Khi đã có chứng chỉ Enterprise hoặc Ad-Hoc (Apple Developer Program):** Thêm các Secrets sau vào GitHub Repo:
  - `IOS_P12_BASE64` (file `.p12` đã mã hóa base64)
  - `IOS_P12_PASSWORD` (mật khẩu file `.p12`)
  - `IOS_APP_PROFILE_BASE64` (file `.mobileprovision` cho `com.pineshield.dns`)
  - `IOS_EXT_PROFILE_BASE64` (file `.mobileprovision` cho `com.pineshield.dns.tunnel`)
  - `IOS_EXPORT_METHOD` (`enterprise` hoặc `ad-hoc`)
  - `OTA_IPA_URL` (URL HTTPS nơi bạn đặt file `PineShield.ipa`, ví dụ GitHub Releases)
- Sau khi workflow xuất ra `PineShield.ipa` và `manifest.plist`, đặt `manifest.plist` vào `docs/ota/manifest.plist` (hoặc release `latest`), trang web ở Phần 1 sẽ tự động hiện nút cài app 1 chạm qua `itms-services://`.

---

## Phần 5: Chạy thử và kiểm tra ngay trên máy Windows

Máy Windows chỉ cần có **Python 3**:

```powershell
# 1. Đồng bộ rule từ rules/ sang JS Worker, Swift và hồ sơ .mobileconfig
python scripts/build_assets.py
python scripts/build_assets.py --check

# 2. Chạy toàn bộ bộ test tự động (DNS DoH + Kho Video 100 GB + tính toàn vẹn repo)
python -m unittest discover -s tests -v

# 3. Bật trang web xem trước DNS tại http://127.0.0.1:8080
python scripts/dev_server.py --port 8080

# 4. Bật trình mô phỏng Kho Video 100 GB cục bộ tại http://127.0.0.1:8090
python scripts/vault_dev_server.py --port 8090
```

Nếu muốn sửa danh sách chặn, bạn chỉ cần sửa 3 file nguồn duy nhất:
- [`rules/allowlist.txt`](rules/allowlist.txt): tên miền video/hệ thống luôn được bảo vệ (Allowlist luôn thắng ở mức khớp dài bằng/hơn).
- [`rules/blocklist-standard.txt`](rules/blocklist-standard.txt): các mạng quảng cáo bên thứ 3 & host quảng cáo riêng.
- [`rules/blocklist-strict.txt`](rules/blocklist-strict.txt): telemetry, đo lường và crash tracker bổ sung.

Sau khi sửa, chạy lại `python scripts/build_assets.py` để tự động cập nhật tất cả các thành phần.

---

## Lưu ý minh bạch về giới hạn kỹ thuật trên iOS 18–27

- Dự án chỉ sử dụng API chính thống của Apple (`com.apple.dnsSettings.managed`, `NEPacketTunnelProvider`, `AVPlayer`, `WKContentRuleListStore`) và API chính thức của YouTube (`YouTube Data API v3` + `youtube-nocookie.com`).
- Dự án **không** chỉnh sửa/crack ứng dụng PineDrama hoặc YouTube, **không** giả mạo thiết bị để vượt quyền lợi YouTube Premium, và **không** vượt cơ chế xác thực máy chủ đối với quảng cáo có thưởng.
