# RustDesk Server Self-Host (PinePlay Remote 60 FPS)

Cấu hình này chạy song song `pineplay-bridge` (chat & duyệt lệnh Vàng từ iOS) để cung cấp luồng điều khiển màn hình **60 FPS độ trễ thấp**.

## 1. Khởi chạy
```bash
cd pineplay-rust/deploy/rustdesk
docker compose up -d
```

## 2. Mở cổng tường lửa
- **Bắt buộc:** `21116` **TCP/UDP** (đăng ký ID, heartbeat & NAT traversal)
- Khuyến nghị bổ sung: `21115` TCP (kiểm tra NAT), `21117` TCP (relay `hbbr`).

## 3. Lấy khóa công khai `ed25519`
```bash
cat ./data/id_ed25519.pub
```
Dán giá trị đó vào mục **Cài đặt → RustDesk 60 FPS → Public Key (ed25519)** trong PinePlay.

> **Bảo mật:** Tuyệt đối **KHÔNG** commit thư mục `data/` hoặc chia sẻ khóa riêng `data/id_ed25519`.
