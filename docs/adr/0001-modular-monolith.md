# ADR 0001: Gateway và dịch vụ model

**Quyết định:** Gateway FastAPI quản lý phiên và điều phối qua HTTP. ASR, phát hiện chữ, OCR, YOLO, SmolVLM và TTS chạy ở các dịch vụ model riêng; NLU dùng URL có sẵn.

**Lý do:** tách dependency Paddle/PyTorch và cho phép hủy worker suy luận khi thiết bị ngắt hoặc phiên kết thúc. Gateway không nạp model và không có hàng đợi GPU tại chỗ.

**Safety:** gọi endpoint YOLO riêng, chạy độc lập với lượt hỏi đáp và chỉ giữ frame mới nhất. Chưa có model đo khoảng cách.

**Quy tắc phụ thuộc:** `gateway → orchestrator/safety/session`; `orchestrator/safety → ai`; `ai/*` không import gateway/orchestrator. `ai/registry.py` khởi tạo các adapter thật; `model_api/` chạy trọng số pretrained.

**Điều kiện xem lại:** nhiều GPU/máy, nhiều team deploy độc lập.
