# Thiết kế lõi PinePlay Đa Cấu Hình & Đồng Bộ PC ↔ Cloud ↔ ĐT

Tài liệu mô tả kiến trúc hệ sinh thái **PinePlay** sau bản cập nhật v0.7: sẵn sàng chia sẻ đa cấu hình, giữ chính sách chỉ phân phối **1 mô hình cá nhân nhẹ nhất**, bảo mật ranh giới giữa **PC ↔ Cloud (Cloudflare Worker/D1) ↔ Điện thoại (iOS)**, và lộ trình nâng cấp **Nấc 2–3 (`pineplay-core` Rust daemon)**.

---

## 1. Chính sách mô hình & 4 hồ sơ phần cứng tự động (`hardware-profile.js`)

PinePlay **chỉ gợi ý và đóng gói 1 mô hình cá nhân nhẹ nhất** (`pineplay-router-v07-lowvram`, fallback phát hiện `pineplay-router-v06-lowvram`). Mô hình `pineplay-brain-8b` tuyệt đối không đóng gói hay gợi ý tải cho người dùng cuối (chỉ bật cho máy phát triển qua `PINEPLAY_BRAIN_ENABLED=1`).

| Hồ sơ (`hw_tier`) | Điều kiện tự dò | Chiến lược chạy | `num_ctx` | Ghi chú |
| --- | --- | --- | --- | --- |
| `cloud_only` | Ollama không phản hồi, RAM < 8 GB, hoặc chưa cài mô hình | Chuyển sang `Gemini Web` | — | Không làm treo máy yếu |
| `light` | RAM 8–14 GB hoặc CPU thuần / VRAM < 3.5 GB | Chỉ chạy router nhẹ | `2048` | Tác vụ code/toán đẩy sang web |
| `balanced_swap` | RAM >= 14 GB, VRAM < 8 GB | Mặc định router nhẹ; luân phiên 8B chỉ khi dev bật cờ & RAM trống >= `max(3072, 20% RAM)` | `2048` / `4096` | Tự xả mô hình cũ (`keep_alive: 0`) trước khi nạp mới |
| `high_spec` | RAM >= 24 GB và VRAM >= 8 GB | Ưu tiên router nhẹ; cho phép 8B khi bật cờ | `2048` / `8192` | `keep_alive: "5m"` |

- `num_thread` mặc định là `"auto"` (bỏ khỏi tham số gửi Ollama để tự căn theo CPU từng máy). Chỉ truyền số nguyên dương khi người dùng hoặc biến môi trường `PINEPLAY_OLLAMA_THREADS` chỉ định rõ.
- `model-manager.js` đọc manifest `desktop/config/shared-model.json` (tải stream ra `.part`, kiểm tra SHA-256, sai thì xóa ngay tệp tạm, hỗ trợ thư mục `models/*.gguf` đi kèm USB/portable).

---

## 2. Hợp đồng đồng bộ v2 & ranh giới bảo mật (`shared/sync-contract.json`)

Envelope thống nhất giữa PC, Cloud (`bridge/worker.js`) và ĐT (`ios/`):

```json
{
  "schema_version": 2,
  "source_device": "pc | mobile",
  "action": "...",
  "args": {},
  "requires_confirm": true,
  "risk_tier": "green | yellow | red",
  "brain_mode": "ROUTER_JSON | CODE_MATH",
  "hw_tier": "cloud_only | light | balanced_swap | high_spec",
  "free_ram_mb": 6400,
  "model_version": "v0.7 | v0.6 | 8b | none",
  "shadow_mismatch": null
}
```

### Quy tắc bảo mật bắt buộc (Cloud + PC)
1. **Xác thực:** Mọi endpoint điều khiển từ xa (`/remote/command`, `/remote/commands`, `/remote/confirm`, `/router/feedback`, `/device/status`) bắt buộc `Authorization: Bearer <session_token>` hợp lệ.
2. **Tầng Đỏ (`unsupported`):** Chặn cứng ngay cả trên Worker (`403`) lẫn PC (`pc-executor.js` + `core-bridge.js`) với `format`, `diskpart`, `regedit`, `bcdedit`, `sfc`, `system32`, `shutdown`/`restart-computer`, `iex(`, `Remove-Item -Recurse` chạm gốc ổ/`Windows`, `rm -rf /`, `.env`, `id_rsa`, và đường dẫn vượt thư mục `..` hoặc symlink escape.
3. **Tầng Vàng (9 action mới + 3 action cũ):** Tuyệt đối không tự chạy. Mọi lệnh từ ĐT bắt buộc ép `requires_confirm: true` (`status: "pending_confirm"`). Giao diện PC/ĐT hiện rõ nguồn `[Từ máy tính]` / `[Từ điện thoại]`, đường dẫn, diff cũ → mới (`fs_patch_file` luôn tự tạo `.bak_8b` trước khi ghi đè).
4. **Opt-in chia sẻ:** Trên PC mặc định `cloudSyncEnabled: false`, `cloudBridgeUrl: ""`, `mobilePairingEnabled: false`.

---

## 3. Lộ trình Nấc 2–3: `pineplay-core` Rust Daemon & Mô hình lớn

Lượt cập nhật v0.7 chỉ dựng sẵn hợp đồng (`core-bridge.js`, `PINEPLAY_CORE_PIPE`) — **chưa viết lại app sang Rust**.

### Nấc 2 — `pineplay-core` Daemon + Shadow Traffic 3 vòng
1. **Giao tiếp IPC nội bộ:** Named Pipe trên Windows (`\\.\pipe\pineplay-core`) / Unix Domain Socket trên macOS & Linux, dùng ring buffer khóa-nhẹ cho luồng log và trạng thái.
2. **Canonical UTF-8 parity:** Hàm `canonicalizeDecision(obj)` sắp xếp khóa đệ quy và giữ nguyên byte UTF-8 (tiếng Việt có dấu & emoji, không thoát `\uXXXX`) để đảm bảo hash SHA-256 giống hệt giữa Node.js, Python và Rust.
3. **Shadow Traffic 1 lượt LLM:** Ở vòng thử nghiệm Nấc 2, quyết định đã có của router được phát lại qua trình kiểm định Rust mà **không gọi LLM lần 2**. Ghi mã lệch không nhạy cảm vào `extra.shadow_mismatch`.
4. **Điều kiện chuyển đổi:** Hoàn thành **3 vòng Shadow Traffic** liên tiếp với tỷ lệ khớp canonical >= **99%** và 0 lỗi rò rỉ tầng đỏ/vàng trước khi chuyển quyền điều phối sang Rust.

### Nấc 3 — Phân tầng `HOT / WARM / COLD` (Sparse MoE) & RPC 50B Dense
1. **Sparse MoE cục bộ trên Windows:**
   - **HOT:** router weights, embeddings, shared experts và attention layers ghim cố định trên VRAM/RAM.
   - **WARM:** các expert hay dùng ánh xạ qua `mmap` + gọi trước `PrefetchVirtualMemory` (hoặc Windows IOCP đọc bất đồng bộ theo dự đoán layer).
   - **COLD:** expert ít kích hoạt lưu trên NVMe, chỉ nạp khi router chọn.
2. **Mô hình 50B+ Dense:** Không ép chạy trên máy cá nhân 16 GB; điều phối qua RPC LAN (máy trạm cùng mạng trỏ bằng `ollamaUrl`) hoặc chuyển sang dịch vụ cloud theo tùy chọn người dùng.
