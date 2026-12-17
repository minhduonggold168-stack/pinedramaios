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

## Phần 3: Kho Video Multi-User 10 GB Free/Gmail (`vault-worker/`) — Cloudflare Workers + D1 + R2

Thư mục [`vault-worker/`](vault-worker/) là nền tảng tải lên & phát lại video riêng tư cho nhiều người dùng:
- **Đăng nhập bằng Gmail:** hỗ trợ cả **đăng ký/đăng nhập bằng mã OTP 6 số gửi qua Gmail** (Resend API) lẫn **đăng nhập trực tiếp bằng Gmail (Google OAuth)**.
- **Mặc định 10 GB miễn phí cho mỗi tài khoản (Gói Free):** mỗi người dùng có thư mục riêng (`users/<user_id>/...`), không nhìn thấy hay xóa nhầm video của người khác.
- **Chống tràn dung lượng đồng thời (`upload_reservations` trên Cloudflare D1):** giữ chỗ dung lượng ngay khi bắt đầu upload, tự hết hạn sau 6 giờ nếu bỏ dở; đồng thời giữ trần tổng hệ thống 100 GB (mảnh **16 MB** tải song song 2–6 luồng, tua video `HTTP Range 206`).

### Cách bật PineVault Multi-User qua GitHub Actions:
1. Đăng nhập [Cloudflare Dashboard](https://dash.cloudflare.com/) → bật dịch vụ **R2** (10 GB đầu miễn phí, $0 egress; dùng đủ 100 GB khoảng $1.35/tháng) và **D1** (miễn phí).
2. Vào GitHub Repo → **Settings → Secrets and variables → Actions**, thêm:
   - `CLOUDFLARE_API_TOKEN` (quyền *Edit Cloudflare Workers*, *Workers R2 Storage Edit*, *D1 Edit*)
   - `CLOUDFLARE_ACCOUNT_ID`
   - **Gửi mã xác thực Gmail (OTP):** thêm `RESEND_API_KEY` (tạo miễn phí tại [resend.com](https://resend.com), 3.000 email/tháng) và tùy chọn `EMAIL_FROM` (ví dụ `PineVault <noreply@ten-mien-cua-ban.com>`).
   - **Đăng nhập trực tiếp bằng Gmail (Google OAuth):** tạo OAuth 2.0 Client trên [Google Cloud Console](https://console.cloud.google.com/) (Authorized redirect URI: `https://pinevault-100gb.<ten-tai-khoan>.workers.dev/api/auth/google/callback`) rồi thêm `GOOGLE_CLIENT_ID` và `GOOGLE_CLIENT_SECRET`.
   - *(Tùy chọn)* `SESSION_SECRET`: chuỗi ký token phiên (nếu bỏ trống, workflow sẽ tự sinh ngẫu nhiên 1 lần).
3. Chạy workflow **Deploy PineVault (Workers + D1 + R2)** trên tab **Actions** (workflow tự tạo R2 bucket, D1 database, chạy migration `0001_init.sql` và deploy Worker).
4. Mở link `https://pinevault-100gb.<ten-tai-khoan>.workers.dev` trên trình duyệt hoặc dán vào **Tab 1 (Kho 100GB)** trong app iOS!

---

## Phần 3B: Triển khai Online 24/7 Miễn Phí (160–200 GB trên Oracle Cloud Always Free / VPS Linux)

Nếu muốn **miễn phí hoàn toàn dung lượng ~160–200 GB** (không cần trả phí lưu trữ R2) bằng 1 VPS miễn phí trọn đời (như Oracle Cloud Always Free ARM64) hoặc bất kỳ VPS Linux nào (Ubuntu/Debian):

1. Tạo 1 máy ảo Ubuntu trên Oracle Cloud Always Free (cấp sẵn tối đa 200 GB ổ đĩa miễn phí + 10 TB băng thông/tháng).
2. Trong **Oracle Cloud Console → Networking → VCN → Security List**, mở cổng **TCP 80** và **TCP 443** (`0.0.0.0/0`).
3. SSH vào VPS và chạy đúng các lệnh sau:
   ```bash
   git clone https://github.com/minhduonggold168-stack/pinedramaios.git
   cd pinedramaios
   bash deploy/vps/install.sh
   ```
   Script sẽ tự cài Docker, tự sinh `SESSION_SECRET`, tự tạo chứng chỉ **HTTPS miễn phí** (qua `sslip.io` + Caddy), và chạy container online 24/7 với hạn mức mặc định **10 GB Free / tài khoản Gmail** (tổng kho **160 GB**).
4. Nếu Ubuntu trên Oracle mặc định chặn tường lửa `iptables`, mở thêm 2 dòng này:
   ```bash
   sudo iptables -I INPUT 6 -m state --state NEW -p tcp --dport 80 -j ACCEPT
   sudo iptables -I INPUT 6 -m state --state NEW -p tcp --dport 443 -j ACCEPT
   ```
5. Điền `RESEND_API_KEY` (gửi mã xác thực Gmail) và/hoặc `GOOGLE_CLIENT_ID` + `GOOGLE_CLIENT_SECRET` (đăng nhập trực tiếp bằng Gmail) vào file `deploy/vps/.env`, sau đó khởi động lại:
   ```bash
   cd ~/pinedramaios/deploy/vps && docker compose --env-file .env up -d
   ```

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
