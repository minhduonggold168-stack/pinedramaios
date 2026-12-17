# PinePlay Bridge (Cloudflare Workers + D1, 0$ không cần R2)

Trạm điều phối siêu nhẹ giữ URL động (`trycloudflare.com`) của máy chủ Windows `PineVault` trong bảng `app_config` trên Cloudflare D1 (`$0`, không cần thẻ quốc tế, **không đụng vào `vault-worker/` hay R2**).

> [!WARNING]
> **Tuyệt đối KHÔNG kết nối thẳng thư mục gốc của repo `pinedramaios` vào luồng tạo Worker trên web Cloudflare.** Việc kết nối thẳng repo gốc có thể kích hoạt cấu hình R2 của `vault-worker/`. Chỉ triển khai riêng thư mục `bridge/` này.

---

## Cách 1: Triển khai nhanh trên PowerShell (`npx wrangler`)

Yêu cầu máy Windows đã cài Node.js (`npx`). Mở PowerShell ngay tại thư mục `bridge/`:

```powershell
cd bridge
npx wrangler login
npx wrangler d1 create pineplay-bridge-db
```

1. Copy giá trị `database_id` vừa tạo và dán vào file `bridge/wrangler.toml` thay cho `"DAN_DATABASE_ID_VAO_DAY"`.
2. Khởi tạo bảng D1 từ xa:

```powershell
npx wrangler d1 execute pineplay-bridge-db --remote --file=./schema.sql
```

3. Tạo secret `ADMIN_TOKEN` (chuỗi ngẫu nhiên dài tự chọn — ghi nhớ để nhập vào `scripts/pinevault.local.ps1`):

```powershell
npx wrangler secret put ADMIN_TOKEN
```

4. Deploy Worker:

```powershell
npx wrangler deploy
```

---

## Cách 2: Triển khai trực tiếp trên Web Dashboard Cloudflare (Không cần Node.js)

1. Vào **Cloudflare Dashboard → Workers & Pages → Create → Create Worker** (chọn **Start with Hello World!**, đặt tên `pineplay-bridge` — không gắn Git repo).
2. Bấm **Edit code**, xóa code mẫu và dán toàn bộ nội dung file `bridge/worker.js` vào rồi bấm **Deploy**.
3. Vào **Storage & Databases → D1 SQL Database → Create** tạo database tên `pineplay-bridge-db`.
4. Mở tab **Console** của D1 vừa tạo, dán nội dung `bridge/schema.sql` và bấm **Execute**:
   ```sql
   CREATE TABLE IF NOT EXISTS app_config (
     key TEXT PRIMARY KEY,
     value TEXT NOT NULL,
     updated_at TEXT NOT NULL
   );
   ```
5. Quay lại Worker `pineplay-bridge` → **Settings → Bindings → Add**:
   - Chọn **D1 Database**, Variable name: **`DB`**, chọn **`pineplay-bridge-db`**.
6. Vẫn trong **Settings → Variables and Secrets → Add**:
   - Chọn type **Secret**, Name: **`ADMIN_TOKEN`**, nhập mật khẩu bí mật của bạn rồi **Deploy/Save**.

---

## Kiểm tra nhanh sau khi Deploy

- `GET https://pineplay-bridge.<subdomain>.workers.dev/health` → `{"ok":true}`
- `GET https://pineplay-bridge.<subdomain>.workers.dev/config` → `{"vault_url":"","updated_at":null}`

Sau đó:
1. Tạo file cục bộ `scripts/pinevault.local.ps1` (đã nằm trong `.gitignore`, không bị push lên Git):
   ```powershell
   $env:PINEPLAY_BRIDGE_URL = "https://pineplay-bridge.<subdomain>.workers.dev/config"
   $env:PINEPLAY_ADMIN_TOKEN = "<TOKEN_BAN_DA_DAT_O_TREN>"
   ```
2. Điền `BRIDGE_CONFIG_URL` vào `ios/PineShield/AppConfig.swift` và `docs/app.js` rồi commit để app iOS và trang GitHub Pages tự lấy URL máy chủ mới nhất.
