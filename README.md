# PineShield & PinePlay Lite — iOS 18–27

**PineShield** & **PinePlay Lite** giúp bạn:
1. Lọc tên miền quảng cáo & theo dõi bên thứ 3 trên **iOS 18, iOS 26, iOS 27** bằng **Encrypted DNS (DoH)** chính thống của Apple.
2. Xây dựng **Kho Video cá nhân multi-user (10 GB Free / tài khoản Gmail)** với **nghe nền khi tắt màn hình như Spotify**, điều khiển Màn hình khóa & AirPods, Mini-Player, hẹn giờ ngủ, tốc độ 0.5x–2.0x và **lưu Offline**.
3. Xem **YouTube Lite** nhẹ hơn, tiết kiệm pin/RAM hơn web nhờ SwiftUI native + `YouTube Data API v3` + `youtube-nocookie.com` + Playlist & Hàng đợi.

---

## Phần 1: Dùng ngay lọc DNS trong 5 phút (Miễn phí, 1 chạm trên Safari, không cần chứng chỉ Apple)

1. Trên GitHub, mở [Settings → Pages](https://github.com/minhduonggold168-stack/pinedramaios/settings/pages) → tại mục **Build and deployment → Source** chọn **GitHub Actions**.
2. Trang web tải hồ sơ & app: `https://minhduonggold168-stack.github.io/pinedramaios/`
3. Kho tải file `.ipa` & `.mobileconfig` mới nhất: `https://github.com/minhduonggold168-stack/pinedramaios/releases/latest`
4. Mở trang web bằng **Safari** trên iPhone → bấm tải hồ sơ DNS → **Cho phép** → vào *Cài đặt → Đã tải về hồ sơ → Cài đặt* là xong (không bị thu hồi sau 7 ngày).

---

## Phần 2: Bộ lọc DoH riêng trên Cloudflare Worker (`worker/`)

1. Tạo tài khoản miễn phí tại [Cloudflare](https://dash.cloudflare.com/) (100.000 truy vấn/ngày).
2. Thêm GitHub Secrets: `CLOUDFLARE_API_TOKEN`, `CLOUDFLARE_ACCOUNT_ID`.
3. Chạy workflow **Deploy Cloudflare Worker** trên tab **Actions**, sau đó mở `https://pineshield-doh.<ten-worker>.workers.dev` trên Safari iPhone.

---

## Phần 3: Kho Video Multi-User 10 GB Free/Gmail (`vault-worker/` & Docker VPS)

- **Đăng nhập Gmail:** hỗ trợ mã OTP 6 số gửi qua Gmail (Resend API) và đăng nhập trực tiếp bằng Gmail (Google OAuth 2.0).
- **Mỗi tài khoản 10 GB miễn phí:** tách thư mục `users/<user_id>/...`, giữ chỗ upload đồng thời bằng Cloudflare D1 / SQLite WAL, ghép mảnh 16 MB song song và tua `HTTP Range 206`.
- **Cloudflare Workers + D1 + R2 (`vault-worker/`):** dùng workflow `Deploy PineVault (Workers + D1 + R2)` với Secrets `CLOUDFLARE_API_TOKEN`, `CLOUDFLARE_ACCOUNT_ID`, `RESEND_API_KEY`, `GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET`, `SESSION_SECRET`.
- **VPS Miễn phí 24/7 (`deploy/vps/`):** hỗ trợ Oracle Cloud Always Free (160–200 GB ổ đĩa miễn phí + Caddy tự động HTTPS):
  ```bash
  git clone https://github.com/minhduonggold168-stack/pinedramaios.git
  cd pinedramaios
  bash deploy/vps/install.sh
  ```

---

## Phần 4: Giao diện chuẩn YouTube OLED Dark + Apple Glass & Chữ ký số

Thư mục [`ios/`](ios/) sử dụng **một giao diện tối giản sang trọng chuẩn Apple/YouTube** ([`UnifiedAppView.swift`](ios/PineShield/UnifiedAppView.swift)) cho cả 2 bản build (target `iOS 18.0+`, tràn viền full-screen iPhone nhờ cấu hình `UILaunchScreen` chính xác):

1. **Trang chủ (`PinePlay`):** Bảng tin 16:9 tràn viền tự động đề xuất video mới từ nguồn Atom RSS chính thức của YouTube (không cần API Key; tự nâng cấp lên Trending Việt Nam khi thêm API Key), chip danh mục (*Tất cả · Kênh đăng ký · Âm nhạc · Trò chơi · Giải trí · Công nghệ · Tin tức · Kiến thức · Kho của tôi*), kéo để làm mới và tìm kiếm toàn màn hình.
2. **Xem video chuẩn YouTube (`YouTubePlayerSheet`):** Khung phát `youtube-nocookie.com`, nút **Đăng ký kênh**, lưu **Playlist**, **Xem sau**, tốc độ `0.5x–2.0x`, hẹn giờ ngủ và danh sách **Đề xuất tiếp theo** ngay bên dưới.
3. **Bạn (`UnifiedLibraryView`):** Hồ sơ người dùng, băng chuyền *Video đã xem*, và hàng thẻ xếp lớp chuẩn YouTube (*Video đã thích · Xem sau & Hàng đợi · Video của bạn 10 GB · Video đã tải Offline · Playlist*). Video Kho 10 GB phát nền khi khóa màn hình như Spotify và điều khiển trên Màn hình khóa/AirPods.
4. **Lá chắn DNS & Cài đặt nhanh:** Nút khiên/bánh răng mở trang cài đặt tài khoản Gmail 10 GB, API Key và **cài hồ sơ DNS 1 chạm qua Safari** (cộng thêm `NEPacketTunnelProvider` tích hợp khi bật `PINESHIELD_TUNNEL`).

Hai file `.ipa` xuất ra từ [`ios-build.yml`](.github/workflows/ios-build.yml):
- **`PinePlay-Lite-unsigned.ipa` (Khuyên dùng cho sideload miễn phí & TestFlight):** Gồm đầy đủ giao diện hợp nhất 3 Tab ở trên (kể cả cài DNS 1 chạm qua Safari), bỏ quyền `NetworkExtension` trả phí để cài được ngay bằng **Apple ID miễn phí** (AltStore / SideStore / Sideloadly).
- **`PineShield-unsigned.ipa` (Full):** Gồm toàn bộ giao diện hợp nhất + extension `NEPacketTunnelProvider` tích hợp (yêu cầu chứng chỉ Apple Developer trả phí).

### Cách chia sẻ công khai cho người khác tải trực tiếp (TestFlight / Enterprise / Sideload)
- **Chưa có chứng chỉ trả phí ($0):** Workflow [`.github/workflows/ios-build.yml`](.github/workflows/ios-build.yml) tự xuất sẵn cả `PinePlay-Lite-unsigned.ipa` và `PineShield-unsigned.ipa` lên GitHub Releases. Người dùng khác có thể tự sideload `PinePlay-Lite-unsigned.ipa` bằng AltStore / SideStore / Sideloadly với Apple ID miễn phí (tối đa 3 app / Apple ID miễn phí).
- **Đã có Apple Developer ($99/năm) — Khuyên dùng TestFlight Public Link (tới 10.000 người cài trực tiếp qua link):**
  Thêm các Secrets sau vào GitHub Repo (**Settings → Secrets and variables → Actions**):
  - `IOS_P12_BASE64` (chứng chỉ Distribution `.p12` mã hóa base64)
  - `IOS_P12_PASSWORD` (mật khẩu `.p12`)
  - `IOS_LITE_PROFILE_BASE64` (App Store Connect `.mobileprovision` cho `com.pineshield.lite`)
  - *(Tùy chọn cho bản Full)* `IOS_APP_PROFILE_BASE64` (`com.pineshield.dns`) & `IOS_EXT_PROFILE_BASE64` (`com.pineshield.dns.tunnel`)
  - **Bật tự động đẩy lên TestFlight:** thêm `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_PRIVATE_KEY_BASE64` (nội dung file `AuthKey_XXX.p8`). Khi chạy CI, GitHub Actions sẽ tự đóng gói bản đã ký và upload thẳng lên App Store Connect / TestFlight!
- **Ad-Hoc (tối đa 100 máy theo UDID) hoặc Enterprise OTA:** cấu hình `IOS_EXPORT_METHOD` (`ad-hoc` hoặc `enterprise`) và `OTA_IPA_URL`.

---

## Phần 5: Chạy thử và kiểm tra ngay trên máy Windows

```powershell
# 1. Đồng bộ rule từ rules/ sang JS Worker, Swift và hồ sơ .mobileconfig
python scripts/build_assets.py --check

# 2. Chạy toàn bộ bộ test tự động (DNS DoH + Kho Video 10 GB + tính toàn vẹn repo)
python -m unittest discover -s tests -v

# 3. Bật trang web xem trước DNS tại http://127.0.0.1:8080
python scripts/dev_server.py --port 8080

# 4. Bật trình mô phỏng Kho Video 10 GB cục bộ tại http://127.0.0.1:8090
python scripts/vault_dev_server.py --port 8090
```

---

## Lưu ý minh bạch về giới hạn kỹ thuật trên iOS 18–27

- Dự án chỉ sử dụng API chính thống của Apple (`com.apple.dnsSettings.managed`, `NEPacketTunnelProvider`, `AVPlayer`, `MPNowPlayingInfoCenter`, `WKContentRuleListStore`) và API chính thức của YouTube (`YouTube Data API v3` + `YouTube IFrame Player API` trên `youtube-nocookie.com`).
- Chỉ video cá nhân trong **Kho Video** hỗ trợ phát nền khi tắt màn hình và tải Offline; video từ `youtube.com` vẫn tuân theo giới hạn chính thống của YouTube (không giả mạo YouTube Premium).
- Dự án **không** chỉnh sửa/crack ứng dụng PineDrama hoặc YouTube và **không** vượt cơ chế xác thực máy chủ đối với quảng cáo có thưởng.
