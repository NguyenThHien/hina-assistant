# Hina

Ứng dụng Flutter hỗ trợ đọc chữ, tìm đồ vật, mô tả ảnh và hỏi đáp bằng tiếng Việt. Server FastAPI gọi API cho ASR, NLU, OCR, Detection, VLM và TTS. Không cần khởi chạy các dịch vụ model local cũ.

## Setup

Cần Python 3.12, uv, Flutter, Android SDK và JDK.

```powershell
Set-Location D:\Hina-Assistant\server
uv sync --locked
if (-not (Test-Path .env)) { Copy-Item .env.example .env }
```

Điền khóa trong `server/.env` theo [hướng dẫn API và cấu hình](docs/api-setup.md). `IMAGE_MODEL` và `NLU_MODEL` phải đọc được ảnh (model đọc chữ mặc định là `NLU_MODEL`). Các ngưỡng và thời gian nằm trong [server/.env.example](server/.env.example), được kiểm tra tại [limits.py](server/src/hina/core/limits.py); khóa và tham số triển khai nằm ở [settings.py](server/src/hina/core/settings.py).

```powershell
uv run uvicorn hina.main:app --host 0.0.0.0 --port 8000 --workers 1
```

Kiểm tra `http://127.0.0.1:8000/health`. Endpoint này xác nhận gateway hoạt động, không khẳng định các API bên ngoài đã được cấp quyền. Đặt `HINA_DEBUG=true` để mở trang `http://127.0.0.1:8000/debug` từ máy server: ảnh và âm thanh App gửi, từng bước xử lý (nhận gì, trả gì, mất bao lâu, lỗi gì), khung hình cảnh báo kèm lý do cảnh báo hay không. Dữ liệu chỉ giữ trong RAM.

## Chạy App Android

Bật gỡ lỗi USB, kết nối điện thoại rồi chạy:

```powershell
Set-Location D:\Hina-Assistant\mobile
$adb = "$env:LOCALAPPDATA\Android\Sdk\platform-tools\adb.exe"
& $adb devices -l
& $adb reverse tcp:8000 tcp:8000
flutter pub get
flutter run --dart-define=HINA_SERVER=http://127.0.0.1:8000
```

Cấp quyền micro và camera, rồi bấm nút hoặc chạm màn hình và nói yêu cầu. Mỗi lúc Hina xử lý một yêu cầu. Giữ màn hình 5 giây để kết thúc phiên. Cảnh báo vật cản bật/tắt trong Cài đặt. Hướng dẫn Wi-Fi và APK: [mobile/README.md](mobile/README.md).

## Kiểm tra

```powershell
Set-Location D:\Hina-Assistant\server
uv run pytest -q tests
uv run ruff check src tests
Set-Location ..\mobile
flutter analyze
flutter test
```

ASR và Detection/OCR dùng confidence trực tiếp từ API. Confidence NLU là điểm model tự đánh giá, chưa được hiệu chuẩn. Các thời gian trong PDF là hạn chờ; quá hạn sẽ chạy nhánh lỗi hoặc TTS dự phòng. Safety cần model có đủ lớp vật cản và endpoint đáp ứng tốc độ thực tế; ảnh RGB và diện tích vùng phát hiện không cung cấp khoảng cách mét hay chứng minh đường đi an toàn. Cần đo trên điện thoại và endpoint đã chọn trước khi nghiệm thu luồng này.

## Tài liệu

- [Cấu trúc thư mục server và App](docs/structure.md)
- [Sơ đồ tuần tự từng chức năng](docs/sequences.md)
- [Giao thức App và máy chủ](docs/protocol.md)
- [API và cấu hình](docs/api-setup.md)
