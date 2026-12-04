# Hina

Ứng dụng Android hỗ trợ người khiếm thị đọc chữ, mô tả cảnh và hỏi đáp bằng giọng nói. App viết bằng Flutter; server FastAPI xử lý ảnh, âm thanh và cảnh báo vật cản.

## Cài đặt

Cần Python 3.12, uv, Flutter, Android SDK và JDK. Lệnh dưới đây dùng PowerShell, dự án ở `D:\Hina`; đổi đường dẫn nếu đặt ở nơi khác.

### Server

Chạy lần đầu:

```powershell
Set-Location D:\Hina\server
uv sync --locked
uv venv --python 3.12 .venv-models
uv pip install --python .venv-models\Scripts\python.exe -e ".[model-asr,model-ocr,model-objects,model-vlm,model-tts]"
uv venv --python 3.12 .venv-paddle
uv pip install --python .venv-paddle\Scripts\python.exe -e ".[model-text]"

if (-not (Test-Path .env)) { Copy-Item .env.example .env }
```

Trong `server/.env`, điền `HINA_JWT_SECRET` (ít nhất 32 ký tự), `HINA_MODEL_API_KEY` và URL NLU tại `HINA_NLU_URL`. Dùng hai khóa ngẫu nhiên khác nhau. Không đưa `.env` lên GitHub.

Cấu hình khi chạy thử trên CPU:

```dotenv
HINA_DEBUG=true
HINA_MODEL_DEVICE=cpu
HINA_MODEL_CPU_THREADS=2
HINA_MODEL_VLM_IMAGE_SIZE=512
HINA_MODEL_WARMUP_ON_START=true
HINA_MODEL_PADDLE_MKLDNN=false
HINA_DETECTOR_TIMEOUT_S=10
HINA_SAFETY_FRAME_TIMEOUT_S=10
```

### Model

Mỗi dòng trong bảng là một dịch vụ, chạy trong một cửa sổ PowerShell riêng. NLU dùng API có sẵn; các model còn lại chạy local.

| Chức năng | Model | `$kind` | `$port` | `$venv` |
|---|---|---|---|---|
| Nhận dạng giọng nói | PhoWhisper-tiny | `asr` | 8001 | `.venv-models` |
| Tìm vùng chữ | PP-OCRv5_mobile_det | `text` | 8002 | `.venv-paddle` |
| Đọc chữ | VietOCR vgg_seq2seq | `ocr` | 8003 | `.venv-models` |
| Tìm đối tượng | YOLO11n | `objects` | 8004 | `.venv-models` |
| Mô tả / hỏi đáp ảnh | SmolVLM-256M-Instruct | `vlm` | 8005 | `.venv-models` |
| Tổng hợp giọng nói | MMS-TTS tiếng Việt | `tts` | 8006 | `.venv-models` |
| Cảnh báo vật cản | YOLO11n + logic | `objects` | 8007 | `.venv-models` |

Trong mỗi cửa sổ, sửa ba biến đầu theo bảng rồi chạy khối này:

```powershell
$kind = "asr"
$port = 8001
$venv = ".venv-models"

Set-Location D:\Hina\server
$env:HINA_MODEL_KIND = $kind
$env:HF_HOME = "D:\Hina\.cache\huggingface"
$env:HINA_MODEL_CACHE_DIR = "D:\Hina\.cache\hina-models"
$weights = "D:\Hina\.cache\hina-models\yolo11n.pt"
$env:HINA_MODEL_OBJECTS_MODEL = if (Test-Path $weights) { $weights } else { "yolo11n.pt" }
& "D:\Hina\server\$venv\Scripts\python.exe" -m uvicorn hina.model_api.main:app --host 127.0.0.1 --port $port --workers 1
```

Lần đầu cần mạng để tải trọng số. Đợi model nạp xong trước khi dùng app.

### Gateway

Mở thêm một cửa sổ:

```powershell
Set-Location D:\Hina\server
& ".\.venv\Scripts\python.exe" -m uvicorn hina.main:app --host 0.0.0.0 --port 8000 --workers 1
```

Kiểm tra trong cửa sổ khác:

```powershell
Invoke-RestMethod http://127.0.0.1:8000/health
8001..8007 | ForEach-Object {
    Write-Host "Port $_"
    Invoke-RestMethod "http://127.0.0.1:$_/health"
}
```

Gateway phải trả `status: ok`, bảy model phải trả `ready: true`. Dừng dịch vụ bằng `Ctrl+C` tại cửa sổ tương ứng; không chạy hai dịch vụ cùng cổng.

## Chạy app

Bật **Gỡ lỗi USB**, cắm điện thoại và cho phép máy tính truy cập. Cần có `flutter` trong PATH.

```powershell
Set-Location D:\Hina\mobile
$adb = "$env:LOCALAPPDATA\Android\Sdk\platform-tools\adb.exe"
& $adb devices -l
& $adb reverse tcp:8000 tcp:8000
flutter pub get
flutter run --dart-define=HINA_SERVER=http://127.0.0.1:8000
```

Các lệnh ADB trên dùng khi chỉ có một thiết bị kết nối. Cấp quyền camera và micro trên app. Giữ cáp khi thử; sau khi cắm lại, chạy lại `adb reverse`. Hướng dẫn Wi-Fi và xuất APK: [mobile/README.md](mobile/README.md).

## Sử dụng

1. Hướng camera về văn bản hoặc cảnh cần xem.
2. Bấm **Bắt đầu trò chuyện**, nói yêu cầu rồi bấm **Dừng và gửi**.
3. Đợi phản hồi, bấm **Ghi âm lại** để hỏi tiếp.
4. Nói hoặc bấm kết thúc, sau đó xác nhận.

Ví dụ: “Bạn hãy đọc văn bản trước mặt tôi”, “Mô tả cảnh vật phía trước”, “Phía trước có những đồ vật gì?”.

Khi bắt đầu bằng giọng nói, app tự gửi sau khoảng 1 giây im lặng. Khi bắt đầu bằng nút, app chờ bấm dừng. Cả hai chế độ giới hạn bản thu 10 giây. Cảnh báo được ưu tiên trước kết quả; app xuống nền hoặc mất kết nối sẽ dừng phiên.

## Màn debug

Đặt `HINA_DEBUG=true` trong `server/.env`, khởi động lại gateway rồi mở [localhost:8000/debug](http://127.0.0.1:8000/debug) trên máy server.

- Xem trạng thái phiên, input/output, thời gian và lỗi từng khối ASR → NLU → OCR/VLM → TTS.
- Nghe bản thu và xem ảnh của câu hỏi khi phiên còn mở.
- Lọc theo mã phiên hoặc `#1`, `#2`; bỏ chọn **Ẩn chi tiết quét vật cản** để xem Safety.
- Dùng **Kiểm tra NLU trực tiếp** để thử câu gõ tay. Nếu nhãn sai, so sánh với văn bản ASR trước khi kết luận lỗi NLU.

Trang chỉ truy cập được từ máy server. Log giữ tối đa 500 sự kiện trong RAM; khởi động lại gateway sẽ mất log. Ảnh/audio bị xóa khi phiên đóng. **Tạm dừng** và **Xoá màn hình** chỉ tác động màn log, không dừng app.

## Kiểm tra và xử lý lỗi

```powershell
Set-Location D:\Hina\server
uv run pytest -q
uv run ruff check .

Set-Location D:\Hina\mobile
flutter analyze
flutter test
```

| Lỗi | Kiểm tra |
|---|---|
| Cổng bị chiếm / WinError 10048 | Dịch vụ có thể đang chạy; kiểm tra `/health` trước khi mở thêm. |
| ADB không nhận điện thoại | Cáp truyền dữ liệu, quyền gỡ lỗi và trạng thái `device` trong `adb devices`. |
| App mất kết nối USB | Gateway còn chạy và đã tạo lại `adb reverse` chưa. |
| AI lỗi hoặc chậm | Health từng model, log debug và cửa sổ model; đợi warmup xong. |
| NLU trả UNKNOWN | Nghe audio, kiểm tra bản chép ASR, thử lại trong ô NLU trực tiếp. |
| Debug trả 404 | Bật `HINA_DEBUG`, khởi động lại gateway, mở bằng `127.0.0.1`. |

## Giới hạn

ASR vẫn có thể nhận sai; SmolVLM chưa bảo đảm trả lời tiếng Việt. Safety chưa đo khoảng cách thật và chưa được đánh giá độ chính xác khi di chuyển. VAD hiện theo mức âm, chưa nhận riêng “Hina ơi”; app bị buộc dừng không thể nghe để tự mở lại. Docker chưa được chạy kiểm chứng. Khi triển khai Internet cần HTTPS/WSS và kiểm soát truy cập; kiểm tra giấy phép model trước khi phân phối.

Cấu hình: [server/.env.example](server/.env.example), [mobile/.env.example](mobile/.env.example). Giao thức: [docs/protocol.md](docs/protocol.md).
