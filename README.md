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

## Phần 3: Khi nào bạn có chứng chỉ Apple Developer (App iOS Native `.ipa` OTA)

Thư mục [`ios/`](ios/) chứa đầy đủ mã nguồn ứng dụng SwiftUI + `NEPacketTunnelProvider` (target `iOS 18.0+`, hỗ trợ trọn iOS 18, 26, 27) và workflow [`.github/workflows/ios-build.yml`](.github/workflows/ios-build.yml) chạy trên `macos-latest`:

- **Khi chưa nạp chứng chỉ:** GitHub Actions vẫn build được file `PineShield-unsigned.ipa` để kiểm tra biên dịch, nhưng iOS 18–27 không cho cài file chưa ký trực tiếp từ Safari.
- **Khi đã có chứng chỉ Enterprise hoặc Ad-Hoc (Apple Developer Program):** Thêm các Secrets sau vào GitHub Repo:
  - `IOS_P12_BASE64` (file `.p12` đã mã hóa base64)
  - `IOS_P12_PASSWORD` (mật khẩu file `.p12`)
  - `IOS_APP_PROFILE_BASE64` (file `.mobileprovision` cho `com.pineshield.dns`)
  - `IOS_EXT_PROFILE_BASE64` (file `.mobileprovision` cho `com.pineshield.dns.tunnel`)
  - `IOS_EXPORT_METHOD` (`enterprise` hoặc `ad-hoc`)
  - `OTA_IPA_URL` (URL HTTPS nơi bạn đặt file `PineShield.ipa`, ví dụ GitHub Releases)
- Sau khi workflow xuất ra `PineShield.ipa` và `manifest.plist`, đặt `manifest.plist` vào `docs/ota/manifest.plist`, trang web ở Phần 1 sẽ tự động hiện nút cài app 1 chạm qua `itms-services://`.

---

## Phần 4: Chạy thử và kiểm tra ngay trên máy Windows

Máy Windows chỉ cần có **Python 3**:

```powershell
# 1. Đồng bộ rule từ rules/ sang JS Worker, Swift và hồ sơ .mobileconfig
python scripts/build_assets.py
python scripts/build_assets.py --check

# 2. Chạy toàn bộ bộ test tự động (rule matcher, plist, gói DNS RFC 8484, HTTP server)
python -m unittest discover -s tests -v

# 3. Bật trang web xem trước và máy chủ DoH thử nghiệm tại http://127.0.0.1:8080
python scripts/dev_server.py --port 8080
```

Nếu muốn sửa danh sách chặn, bạn chỉ cần sửa 3 file nguồn duy nhất:
- [`rules/allowlist.txt`](rules/allowlist.txt): tên miền video/hệ thống luôn được bảo vệ (Allowlist luôn thắng ở mức khớp dài bằng/hơn).
- [`rules/blocklist-standard.txt`](rules/blocklist-standard.txt): các mạng quảng cáo bên thứ 3 & host quảng cáo riêng.
- [`rules/blocklist-strict.txt`](rules/blocklist-strict.txt): telemetry, đo lường và crash tracker bổ sung.

Sau khi sửa, chạy lại `python scripts/build_assets.py` để tự động cập nhật tất cả các thành phần.

---

## Lưu ý minh bạch về giới hạn kỹ thuật trên iOS 18–27

- Dự án chỉ sử dụng API chính thống của Apple (`com.apple.dnsSettings.managed` và `NEPacketTunnelProvider`) để lọc tên miền ở tầng DNS.
- Dự án **không** chỉnh sửa/crack ứng dụng PineDrama, **không** khai thác lỗi cửa sổ nổi (PiP), và **không** vượt cơ chế xác thực máy chủ đối với quảng cáo có thưởng (rewarded ads mở khóa tập) hoặc quảng cáo phát chung đúng một tên miền với luồng video chính.
