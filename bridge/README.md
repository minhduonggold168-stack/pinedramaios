# PinePlay Bridge (Cloudflare Workers + D1, 0$ không cần R2)

Trạm điều phối Cloud Google + đồng bộ đa tài khoản trên Cloudflare D1 (`$0`, không cần thẻ quốc tế, **không đụng vào `vault-worker/` hay R2**). Không còn dùng PC làm trạm lưu trữ.

> [!WARNING]
> **Tuyệt đối KHÔNG kết nối thẳng thư mục gốc của repo `pinedramaios` vào luồng tạo Worker trên web Cloudflare.** Chỉ triển khai riêng thư mục `bridge/` (hoặc copy-paste trực tiếp file `bridge/worker.js` và `bridge/schema.sql`).

---

## Biến & Secret cần cấu hình trên Cloudflare

1. **D1 Binding:** Variable name **`DB`**, trỏ tới `pineplay-bridge-db`.
2. **Environment Variable (Plaintext):** **`GOOGLE_CLIENT_IDS`** = danh sách Client ID được phép đăng nhập (tách bằng dấu phẩy, ví dụ `xxxx.apps.googleusercontent.com`).
3. **Secret (Encrypted):** **`GOOGLE_DESKTOP_CLIENT_SECRET`** = Client Secret của Desktop OAuth *(nếu Google Cloud OAuth Desktop Client của bạn yêu cầu secret khi đổi mã PKCE — giữ bí mật trên Cloudflare để người dùng app Windows đăng nhập 1 bấm mà không phải tự nhập)*.
4. **Secret (Encrypted):** **`GEMINI_API_KEY`** = khóa Google AI Studio (tùy chọn nếu muốn chia sẻ trợ lý AI chung qua Worker, có rate limit 30 lượt/phút theo từng `user_id`; người dùng cũng có thể tự gắn khóa cá nhân trong Tùy chọn nâng cao).
5. *(Tùy chọn)* **`GEMINI_MODEL_FAST`** (mặc định `gemini-2.5-flash`) và **`GEMINI_MODEL_DEEP`** (mặc định `gemini-2.5-pro`).
6. *(Tùy chọn — WebRTC qua 4G/5G/WAN)* Secret cho endpoint `GET /api/remote/ice-servers`:
   - Ưu tiên Cloudflare Calls TURN (tự cấp credential ngắn hạn `ttl: 3600` giây): **`TURN_TOKEN_ID`**, **`TURN_API_TOKEN`**.
   - Dự phòng TURN tĩnh (nếu không dùng Cloudflare Calls): **`TURN_URL`**, **`TURN_USERNAME`**, **`TURN_CREDENTIAL`**.
   - Nếu chưa đặt secret nào, endpoint vẫn trả về STUN mặc định kèm `turn_configured: false` (không lỗi 500).

---

## Cách 1: Dán trực tiếp trên Web Dashboard Cloudflare (Khuyên dùng)

1. Mở **Storage & Databases → D1 SQL Database → `pineplay-bridge-db` → Console**.
2. Dán toàn bộ nội dung file `bridge/schema.sql` rồi bấm **Execute** để bổ sung bảng `users`, `sessions`, `user_sync_items` (giữ nguyên `app_config`).
3. Quay lại Worker **`pineplay-bridge` → Edit code**, xóa hết mã cũ và dán đè toàn bộ nội dung file `bridge/worker.js` mới rồi bấm **Deploy**.
4. Vào **Settings → Variables and Secrets → Add**:
   - Thêm biến thường **`GOOGLE_CLIENT_IDS`** (nhập Google Desktop OAuth Client ID của bạn).
   - Thêm Secret **`GEMINI_API_KEY`** (nếu muốn chia sẻ proxy Gemini cho tài khoản đăng nhập).

---

## Cách 2: Triển khai bằng `npx wrangler`

```powershell
cd bridge
npx wrangler login
npx wrangler d1 execute pineplay-bridge-db --remote --file=./schema.sql
npx wrangler secret put GEMINI_API_KEY
npx wrangler deploy
```

---

## Kiểm tra nhanh sau khi Deploy

- `GET https://pineplay-bridge.minhduonggold168.workers.dev/health` → `{"ok":true,"auth_mode":"cloud-google"}`
- `GET https://pineplay-bridge.minhduonggold168.workers.dev/config` → trả JSON trạng thái `cloud-google` (chỉ đọc).
