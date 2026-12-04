# Hina — Trợ lý cho người khiếm thị

Flutter Android thu âm/ảnh; FastAPI quản lý phiên, gọi NLU bên ngoài và điều phối pretrained model. Camera và xử lý AI chỉ hoạt động trong phiên. Khi app đang mở nhưng chưa có phiên, VAD vẫn nghe để người dùng nói hoặc bấm Bắt đầu.

Trong `server/src/hina/`: `gateway/` nhận HTTP/WebSocket; `orchestrator/` xử lý lượt hỏi; `ai/` gọi API model; `model_api/` chạy trọng số thật; `safety/` giám sát vật cản; `preprocess/` chuẩn hóa audio/ảnh; `session/` quản lý phiên. Tham số gateway ở `config.py`, tham số model ở `model_api/settings.py`, lỗi HTTP dùng chung ở `errors.py`.

## Luồng hoạt động

1. Bấm Bắt đầu hoặc VAD bắt tiếng nói: thu ngay, đồng thời mở kết nối/khởi động camera. Không chờ mạng mới thu âm.
2. PCM16 mono 16 kHz: giữ tối đa 1 giây trước tiếng nói; toàn bản ghi tối đa 10 giây. Kích hoạt bằng giọng nói thì gửi sau 1 giây im lặng; bắt đầu bằng nút thì chờ Dừng và gửi hoặc đủ giới hạn. Vừa bật micro chưa có đủ dữ liệu thì chỉ dùng phần đệm thực sự có. Bản thu quá nhỏ hoặc quá ngắn được yêu cầu nói lại trước ASR.
3. Trong phiên, gửi JPEG định kỳ; server kiểm tra ảnh, sửa EXIF, giới hạn cạnh 1280 px. Safety nhận frame mới nhất, bỏ frame cũ chưa xử lý.
4. ASR → NLU (`label`, `label_id`, `target_obj`) → OCR / mô tả cảnh / VQA / yêu cầu kết thúc / hỏi lại.
5. OCR tìm vật theo `target_obj`, cắt vùng rồi phát hiện chữ và nhận dạng từng dòng. Không tìm được vật thì đọc chữ toàn ảnh, kèm thông báo. Giới hạn số dòng cấu hình được; vượt giới hạn có thông báo đọc tiếp.
6. Cảnh báo ngắt lời; nguy hiểm lặp tối đa 3 lần cho cùng sự kiện. Kết quả thông thường chờ theo thứ tự, hàng đợi hữu hạn. TTS server lỗi thì điện thoại tự đọc.
7. Kết thúc cần xác nhận bằng giọng nói hoặc nút. Xác nhận xong, mất kết nối hoặc app xuống nền: dừng camera, bản thu, truyền dữ liệu và hủy tác vụ phiên. App ở foreground tiếp tục nghe VAD để mở phiên mới.

VAD hiện dựa trên năng lượng, không phải model nhận riêng từ khóa “Hina ơi”. App bị Android **buộc dừng** không còn nghe micro và không tự mở lại bằng câu gọi.

## Model và endpoint

Mỗi loại chạy một process dịch vụ, một worker inference có thể bị hủy. Tách PaddleOCR khỏi PyTorch; YOLO cho Safety có worker riêng với YOLO tìm vật cho OCR. Gateway vẫn là một FastAPI modular monolith.

| Loại | Pretrained mặc định | Endpoint | Cổng chạy thủ công |
|---|---|---|---|
| ASR | `vinai/PhoWhisper-tiny` | `POST /transcribe` | 8001 |
| Phát hiện chữ | `PP-OCRv5_mobile_det` | `POST /detect` | 8002 |
| Đọc chữ | VietOCR `vgg_seq2seq` | `POST /recognize` | 8003 |
| Tìm vật | `yolo11n.pt` | `POST /detect` | 8004 |
| Caption/VQA | `HuggingFaceTB/SmolVLM-256M-Instruct` | `POST /chat` | 8005 |
| TTS | `facebook/mms-tts-vie` | `POST /tts` | 8006 |
| Safety | `yolo11n.pt` + logic | `POST /detect` | 8007 |

Các endpoint model dùng chung `HINA_MODEL_API_KEY` qua header `X-API-Key`. Chạy trực tiếp dùng địa chỉ local ở `config.py`, cổng 8001–8007 theo bảng; Docker Compose dùng tên service nội bộ. `.env` chỉ cần URL bên ngoài cho NLU: `POST {HINA_NLU_URL}/v1/predict`, body `{"text":"..."}`; không triển khai lại NLU.

Model được nạp trước khi phục vụ nếu `HINA_MODEL_WARMUP_ON_START=true`. `GET /health` của model trả 503 khi chưa sẵn sàng; có thể nạp thủ công bằng `POST /warmup` với key. Khi inference bị hủy/timeout hoặc client ngắt, worker được dừng; request sau phải nạp lại model từ cache. Khi tải trọng số lần đầu cần mạng, dung lượng đĩa và thời gian chờ.

## Cấu hình và chạy Docker

Toàn bộ cấu hình riêng của server nằm ở `server/.env`, mẫu tại [server/.env.example](server/.env.example). Không commit `.env`. Điền `HINA_JWT_SECRET` dài ít nhất 32 ký tự và `HINA_MODEL_API_KEY` ngẫu nhiên; có thể sinh bằng `python -c "import secrets; print(secrets.token_urlsafe(48))"`.

```powershell
# Nếu chưa có cấu hình riêng:
Copy-Item server/.env.example server/.env
# Điền hai secret, kiểm tra HINA_NLU_URL, sau đó:
docker compose up --build
```

Compose đọc `server/.env`, dùng DNS nội bộ cho các model, lưu cache vào volume riêng và đợi model sẵn sàng rồi mới mở gateway ở cổng 8000. Mặc định CPU; thay `HINA_MODEL_DEVICE` theo môi trường đã cài. PyTorch dùng `cuda`, Paddle dùng `gpu:0`; nếu dùng GPU cần cấu hình riêng device cho service `text` và cấp GPU cho container. Worker riêng không đảm bảo ưu tiên GPU vật lý nếu các model vẫn tranh cùng GPU.

## Chạy trên Windows và điện thoại thật

Các lệnh dưới đây dùng thư mục `D:\Hina` và PowerShell. Chỉ sao chép phần lệnh trong khung; không sao chép dấu nhắc `PS D:\Hina>`, `(hina-server)`, `>>` hoặc các dòng `INFO`. Không cần kích hoạt virtualenv vì lệnh gọi trực tiếp Python của từng môi trường.

### 1. Kiểm tra công cụ và cấu hình

Máy cần Python 3.12, `uv`, Flutter, Android SDK và JDK đã cấu hình cho Flutter. Máy hiện tại dùng Flutter ở `C:\dev\flutter`, Android SDK ở `%LOCALAPPDATA%\Android\Sdk`.

```powershell
Set-Location D:\Hina
uv --version
& "C:\dev\flutter\bin\flutter.bat" doctor -v
```

Kiểm tra `D:\Hina\server\.env`. Nếu chưa có, sao chép mẫu bằng lệnh sau; lệnh này không ghi đè cấu hình đang có:

```powershell
if (-not (Test-Path D:\Hina\server\.env)) {
    Copy-Item D:\Hina\server\.env.example D:\Hina\server\.env
}
notepad D:\Hina\server\.env
```

Điền `HINA_JWT_SECRET` ít nhất 32 ký tự và `HINA_MODEL_API_KEY` bằng hai giá trị ngẫu nhiên khác nhau. Giữ URL NLU của bạn trong `HINA_NLU_URL`. Các model khác chạy local, không cần thêm URL bên ngoài. Để thử trên máy hiện tại, kiểm tra các dòng:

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

Không gửi nội dung secret lên chat hoặc đưa vào cấu hình mobile. Sau khi sửa `.env`, khởi động lại dịch vụ liên quan để áp dụng.

### 2. Chuẩn bị môi trường Python khi cài lần đầu

Máy hiện tại đã có `.venv`, `.venv-models` và `.venv-paddle`; nếu vẫn dùng được thì bỏ qua bước này. Khi dựng lại môi trường, chạy lần lượt:

```powershell
Set-Location D:\Hina\server
uv sync --locked
uv venv --python 3.12 D:\Hina\server\.venv-models
uv pip install --python D:\Hina\server\.venv-models\Scripts\python.exe -e ".[model-asr,model-ocr,model-objects,model-vlm,model-tts]"
uv venv --python 3.12 D:\Hina\server\.venv-paddle
uv pip install --python D:\Hina\server\.venv-paddle\Scripts\python.exe -e ".[model-text]"
```

Paddle dùng môi trường riêng để tránh xung đột thư viện với PyTorch. Lần đầu tải model cần Internet và dung lượng đĩa; hãy đợi tải/nạp xong trước khi thử app.

### 3. Khởi động bảy dịch vụ model

Nếu dịch vụ đã chạy và `/health` trả sẵn sàng thì không chạy thêm bản thứ hai. Mỗi khung bên dưới chạy trong **một cửa sổ PowerShell riêng**, giữ cửa sổ mở trong lúc dùng app. Các lệnh thống nhất cache với máy đã thử nghiệm. Safety dùng `HINA_MODEL_KIND=objects` tại cổng riêng 8007.

**Cửa sổ 1 — ASR, cổng 8001:**

```powershell
Set-Location D:\Hina\server
$env:HF_HOME = "D:\Hina\.cache\huggingface"
$env:HINA_MODEL_CACHE_DIR = "D:\Hina\.cache\hina-models"
$env:HINA_MODEL_KIND = "asr"
& "D:\Hina\server\.venv-models\Scripts\python.exe" -m uvicorn hina.model_api.main:app --host 127.0.0.1 --port 8001 --workers 1
```

**Cửa sổ 2 — Phát hiện vùng chữ, cổng 8002:**

```powershell
Set-Location D:\Hina\server
$env:HF_HOME = "D:\Hina\.cache\huggingface"
$env:HINA_MODEL_CACHE_DIR = "D:\Hina\.cache\hina-models"
$env:HINA_MODEL_KIND = "text"
& "D:\Hina\server\.venv-paddle\Scripts\python.exe" -m uvicorn hina.model_api.main:app --host 127.0.0.1 --port 8002 --workers 1
```

**Cửa sổ 3 — Nhận dạng chữ, cổng 8003:**

```powershell
Set-Location D:\Hina\server
$env:HF_HOME = "D:\Hina\.cache\huggingface"
$env:HINA_MODEL_CACHE_DIR = "D:\Hina\.cache\hina-models"
$env:HINA_MODEL_KIND = "ocr"
& "D:\Hina\server\.venv-models\Scripts\python.exe" -m uvicorn hina.model_api.main:app --host 127.0.0.1 --port 8003 --workers 1
```

**Cửa sổ 4 — Tìm đối tượng cho OCR, cổng 8004:**

```powershell
Set-Location D:\Hina\server
$env:HF_HOME = "D:\Hina\.cache\huggingface"
$env:HINA_MODEL_CACHE_DIR = "D:\Hina\.cache\hina-models"
$env:HINA_MODEL_OBJECTS_MODEL = "D:\Hina\.cache\hina-models\yolo11n.pt"
$env:HINA_MODEL_KIND = "objects"
& "D:\Hina\server\.venv-models\Scripts\python.exe" -m uvicorn hina.model_api.main:app --host 127.0.0.1 --port 8004 --workers 1
```

**Cửa sổ 5 — Mô tả cảnh và VQA, cổng 8005:**

```powershell
Set-Location D:\Hina\server
$env:HF_HOME = "D:\Hina\.cache\huggingface"
$env:HINA_MODEL_CACHE_DIR = "D:\Hina\.cache\hina-models"
$env:HINA_MODEL_KIND = "vlm"
& "D:\Hina\server\.venv-models\Scripts\python.exe" -m uvicorn hina.model_api.main:app --host 127.0.0.1 --port 8005 --workers 1
```

**Cửa sổ 6 — TTS, cổng 8006:**

```powershell
Set-Location D:\Hina\server
$env:HF_HOME = "D:\Hina\.cache\huggingface"
$env:HINA_MODEL_CACHE_DIR = "D:\Hina\.cache\hina-models"
$env:HINA_MODEL_KIND = "tts"
& "D:\Hina\server\.venv-models\Scripts\python.exe" -m uvicorn hina.model_api.main:app --host 127.0.0.1 --port 8006 --workers 1
```

**Cửa sổ 7 — Safety, cổng 8007:**

```powershell
Set-Location D:\Hina\server
$env:HF_HOME = "D:\Hina\.cache\huggingface"
$env:HINA_MODEL_CACHE_DIR = "D:\Hina\.cache\hina-models"
$env:HINA_MODEL_OBJECTS_MODEL = "D:\Hina\.cache\hina-models\yolo11n.pt"
$env:HINA_MODEL_KIND = "objects"
& "D:\Hina\server\.venv-models\Scripts\python.exe" -m uvicorn hina.model_api.main:app --host 127.0.0.1 --port 8007 --workers 1
```

Hai lệnh YOLO trên dùng file trọng số đã có trên máy. Nếu cài ở máy mới chưa có file đó, đặt `HINA_MODEL_OBJECTS_MODEL="yolo11n.pt"` để Ultralytics tải trọng số.

### 4. Chạy gateway và kiểm tra trạng thái

Mở **cửa sổ PowerShell thứ 8**:

```powershell
Set-Location D:\Hina\server
& "D:\Hina\server\.venv\Scripts\python.exe" -m uvicorn hina.main:app --host 0.0.0.0 --port 8000 --workers 1
```

Mở một cửa sổ khác để kiểm tra:

```powershell
Invoke-RestMethod http://127.0.0.1:8000/health
8001..8007 | ForEach-Object {
    try {
        $result = Invoke-RestMethod "http://127.0.0.1:$_/health" -TimeoutSec 5
        "Cong $_ : ready=$($result.ready) kind=$($result.kind)"
    } catch {
        "Cong $_ : chua san sang - $($_.Exception.Message)"
    }
}
```

Gateway phải trả `status: ok`; cả bảy model phải trả `ready=True`. `/health` gateway chỉ xác nhận gateway còn sống, không chứng minh các model đã nạp xong.

### 5. Cài và chạy app qua USB

Trên điện thoại: bật **Tùy chọn nhà phát triển → Gỡ lỗi USB**, cắm cáp truyền dữ liệu, mở khóa và chọn **Cho phép gỡ lỗi USB** khi có thông báo.

```powershell
Set-Location D:\Hina\mobile
$adb = "$env:LOCALAPPDATA\Android\Sdk\platform-tools\adb.exe"
& $adb devices -l
```

OPPO đã dùng trong lần thử có mã `DY8HXC7XOZU4LZZ5`. Dòng tương ứng phải hiện `device`. Nếu dùng máy khác, thay mã này trong các lệnh sau bằng mã từ `adb devices -l`.

```powershell
& $adb -s DY8HXC7XOZU4LZZ5 reverse tcp:8000 tcp:8000
& $adb -s DY8HXC7XOZU4LZZ5 reverse --list
& "C:\dev\flutter\bin\flutter.bat" pub get
& "C:\dev\flutter\bin\flutter.bat" run -d DY8HXC7XOZU4LZZ5 --dart-define=HINA_SERVER=http://127.0.0.1:8000
```

Địa chỉ `127.0.0.1` trong bản USB hoạt động nhờ `adb reverse`. Bản build này dùng tham số mặc định của app, gồm VAD `-40 dB` và hạn chờ 120 giây. Cấp quyền **Micro** và **Camera** khi app hỏi. Giữ server/model chạy và cáp kết nối trong lúc thử.

Nếu chỉ muốn xuất APK để cài, thay lệnh `flutter run` bằng:

```powershell
Set-Location D:\Hina\mobile
& "C:\dev\flutter\bin\flutter.bat" build apk --debug --dart-define=HINA_SERVER=http://127.0.0.1:8000
$adb = "$env:LOCALAPPDATA\Android\Sdk\platform-tools\adb.exe"
& $adb -s DY8HXC7XOZU4LZZ5 install --no-streaming -r "D:\Hina\mobile\build\app\outputs\flutter-apk\app-debug.apk"
& $adb -s DY8HXC7XOZU4LZZ5 reverse tcp:8000 tcp:8000
& $adb -s DY8HXC7XOZU4LZZ5 shell am start -n com.hina.hina_mobile/.MainActivity
```

Sau khi rút/cắm lại cáp, kiểm tra ADB rồi chạy lại `reverse`. Không cần build hoặc cài lại chỉ vì mất chuyển tiếp USB.

### 6. Dùng qua Wi-Fi, không cần cáp

Dùng [hướng dẫn Wi-Fi trong README mobile](mobile/README.md#test-qua-wi-fi-không-cần-usb). Máy tính vẫn phải chạy gateway và bảy model. Kiểm tra bằng Chrome **trên điện thoại** rằng `http://<IP máy tính>:8000/health` mở được trước khi build bản Wi-Fi.

IP đã dùng là `172.16.100.37`, có thể thay đổi. Mạng hiện tại từng chặn kết nối giữa laptop và điện thoại dù cùng Wi-Fi; chưa xác nhận Wi-Fi hoạt động. Khi trang health không mở được, cần xử lý mạng/firewall hoặc đổi sang mạng riêng cho cả hai máy. Bản APK USB dùng `127.0.0.1` không tự chuyển thành bản Wi-Fi khi rút cáp.

### 7. Thao tác trên app

1. Mở Hina, cấp quyền, hướng camera sau về vật hoặc văn bản cần xem. Giữ app ở màn hình trước trong lúc thử.
2. Bấm **Bắt đầu trò chuyện**, nói rõ một yêu cầu dưới 10 giây, rồi bấm **Dừng và gửi**. Khi bắt đầu bằng nút, app giữ ghi âm đến khi bấm dừng hoặc chạm giới hạn; không gửi chỉ vì có một khoảng im lặng ngắn.
3. Đợi phản hồi; giữ camera ổn định và xem tiến trình trên màn debug. Bấm **Ghi âm lại** để hỏi tiếp khi app sẵn sàng.
4. Có thể nói để VAD bắt đầu thu khi app đang chờ. Chế độ này tự gửi sau khoảng 1 giây im lặng sau tiếng nói; không cần bấm dừng. VAD theo mức âm nên môi trường ồn có thể kích hoạt ngoài ý muốn.
5. Nói yêu cầu kết thúc hoặc bấm nút kết thúc; xác nhận khi app hỏi. Chọn tiếp tục nếu chưa muốn đóng phiên.

| Chức năng | Câu thử | Cách chuẩn bị |
|---|---|---|
| OCR toàn ảnh | “Bạn hãy đọc văn bản trước mặt tôi.” | Đưa giấy/biển chữ đủ sáng vào khung, giữ yên. |
| OCR theo vật | “Đọc chữ trên chai giúp tôi.” | Vật phải nằm trong ảnh; nếu không tìm thấy vật, app chuyển sang đọc toàn ảnh. |
| Mô tả cảnh | “Mô tả cảnh vật phía trước.” | Hướng camera vào cảnh cần mô tả. |
| Hỏi đáp ảnh | “Phía trước có những đồ vật gì?” | Hỏi về nội dung nhìn thấy trong khung. |
| Kết thúc | “Kết thúc phiên.” | Chờ yêu cầu xác nhận rồi đồng ý hoặc tiếp tục. |

Các ô chức năng trên trang chủ mở màn thu yêu cầu; câu nói vẫn được ASR/NLU phân loại. Phản hồi trạng thái phụ thuộc tùy chọn hướng dẫn giọng nói; kết quả, lỗi và cảnh báo vẫn được đọc. Cảnh báo vật cản có thể ngắt phản hồi thông thường. Chuyển app xuống nền hoặc mất kết nối sẽ dừng phiên; mở lại app để bắt đầu phiên mới.

### 8. Dừng dịch vụ

Kết thúc phiên trên app trước, rồi bấm `Ctrl+C` ở từng cửa sổ gateway/model. Đợi tiến trình dừng xong trước khi chạy lại cùng cổng. Đóng trang debug không dừng server.

## Kiểm thử dành cho phát triển

```powershell
cd server
uv sync --locked
uv run uvicorn hina.main:app --host 0.0.0.0 --port 8000
```

Chạy từng model trong terminal/môi trường riêng; ví dụ ASR:

```powershell
cd server
uv sync --extra model-asr
$env:HINA_MODEL_KIND="asr"
uv run --extra model-asr uvicorn hina.model_api.main:app --port 8001 --workers 1
```

Các extra tương ứng: `model-text`, `model-ocr`, `model-objects`, `model-vlm`, `model-tts`. Safety chạy thêm `model-objects`, cổng 8007. Dùng các cổng local theo bảng trên; nếu đổi máy/cổng thì bổ sung biến URL tương ứng vào `.env`. Dùng container hoặc virtualenv riêng để việc sync extra của một model không thay dependency của tiến trình khác.

```powershell
cd server
uv run pytest -q
uv run ruff check .
```

Kiểm thử server kiểm tra logic, xác thực, giao thức và dữ liệu đầu vào trực tiếp, không thay model bằng dữ liệu giả. Không còn các bài dùng mock để mô phỏng suy luận hoặc vòng đời model. Mobile: [hướng dẫn](mobile/README.md). Giao thức: [docs/protocol.md](docs/protocol.md).

Kiểm tra model thật bằng `python ../benchmarks/check_models.py <loại>` từ `server`, trong môi trường đã cài extra tương ứng. Chạy lần lượt `tts`, `asr`, `objects`, `ocr`, `text`, `vlm`; kết quả và ảnh/âm thanh lưu ở `server/.runtime-check/` (không commit). Paddle và PyTorch dùng môi trường riêng.

Đã chạy trên CPU, RAM khoảng 8 GB, ngày 04/12/2026:

| Khối | Kết quả mẫu thực tế |
|---|---|
| MMS-TTS | Tạo WAV 16 kHz dài 2,91 giây từ câu tiếng Việt. |
| PhoWhisper-tiny | Có bản chép lời, nhưng nhận sai một phần câu TTS; chưa đạt kiểm chứng độ chính xác. |
| YOLO11 + Safety | Phát hiện xe buýt/người; logic trả warning phía trước, không tự tạo số mét. |
| VietOCR | Đọc đúng `NHÀ THUỐC` trên ảnh chữ tạo để thử. |
| PP-OCRv5_mobile_det | Phát hiện vùng chữ; đã sửa lỗi oneDNN/PIR trên CPU bằng `HINA_MODEL_PADDLE_MKLDNN=false`. |
| SmolVLM-256M | Mô tả được ảnh bằng tiếng Anh; câu yêu cầu tiếng Việt trả nội dung không hợp lệ về ngôn ngữ. |

Đã cài bản debug trên OPPO A78 5G, mở phiên và WebSocket qua USB; chưa đánh giá độ chính xác khi di chuyển. Sau khi giới hạn SmolVLM còn một ảnh 512 px và hai luồng CPU, cùng ảnh mẫu mất khoảng 6,9 giây để mô tả và 3,6 giây để hỏi đáp, so với 122/74 giây trước đó. Đây là số đo trên mẫu nhỏ, không phải cam kết độ trễ. Docker chưa được chạy.

## Theo dõi luồng trên máy server

Đặt `HINA_DEBUG=true` trong `server/.env`, khởi động lại gateway rồi mở `http://127.0.0.1:8000/debug` trên laptop. Trang chỉ chấp nhận truy cập từ máy server.

Trang hiển thị trạng thái điện thoại, ASR, NLU, tìm vật/vùng chữ, OCR, SmolVLM, TTS, quét vật cản, thời gian xử lý và lý do hủy/đóng phiên. Mở Đầu vào/Đầu ra để xem chi tiết; NLU giữ nguyên `label`, `label_id`, `confidence`, `scores`, `target_obj` và phiên bản model. Khung phiên có ảnh gửi cùng câu hỏi và bản thu mới nhất để đối chiếu ASR. Ô Kiểm tra NLU trực tiếp gọi API thật từ câu gõ tay.

Nhật ký giữ tối đa 500 sự kiện trong RAM; không lưu khóa hoặc token. Ảnh/bản thu của phiên được xóa khi phiên đóng. Bấm Tạm dừng để đọc log, hoặc lọc theo mã phiên / `#<mã lượt>`.

### Mở màn debug và theo dõi một lượt hỏi

1. Đặt `HINA_DEBUG=true` trong `D:\Hina\server\.env`. Nếu gateway đang chạy với cấu hình cũ, dừng bằng `Ctrl+C` và chạy lại lệnh gateway ở bước 4. Không cần khởi động lại model chỉ để bật trang debug.
2. Trên **laptop chạy server**, mở [http://127.0.0.1:8000/debug](http://127.0.0.1:8000/debug). Trang này không mở qua IP Wi-Fi trên điện thoại.
3. Trên app, bắt đầu một lượt hỏi. Thẻ phiên xuất hiện bên trái; bảng bên phải thêm sự kiện mới tự động. Dùng mã phiên và mã lượt để theo dõi cùng một yêu cầu.
4. Mở **Đầu vào** / **Đầu ra** ở từng dòng để xem JSON. Kiểm tra ảnh gắn với câu hỏi và nghe bản thu đầu vào ngay khi phiên còn mở; ảnh camera mới nhất có thể khác ảnh dùng để trả lời.
5. Nhìn **Thời gian (ms)** để tìm khối chậm; `1000 ms = 1 giây`. Tổng thời gian một lượt còn bao gồm truyền dữ liệu và các khối khác, không chỉ thời gian SmolVLM.

| Giai đoạn | Cần xem |
|---|---|
| Trạng thái điện thoại | Đang ghi âm, đang xử lý hay sẵn sàng; đây là trạng thái app gửi lên. |
| Nhận audio | Có bản thu được gửi chưa; khi vẫn ghi âm thủ công thì chưa có sự kiện này là bình thường. |
| ASR | Văn bản nhận dạng có đúng câu đã nói không; nghe lại audio nếu sai. |
| NLU | `label`, `label_id`, `target_obj`, điểm tin cậy và phản hồi gốc trong `details`. |
| YOLO / PP-OCR / VietOCR | Có tìm được vật/vùng chữ không, nội dung đọc ra là gì. |
| SmolVLM | Ảnh/câu hỏi đầu vào, câu trả lời và thời gian suy luận. |
| TTS / Gửi kết quả | Có tạo âm thanh và gửi kết quả về app không; phân biệt lỗi TTS với lỗi tác vụ trước đó. |
| Hủy / Ngắt kết nối | `reason`, trạng thái và lỗi để biết vì sao lượt hoặc phiên dừng. |

`Đang chạy` cho biết khối đang xử lý; `Hoàn tất` cho biết khối đã trả kết quả, chưa bảo đảm nội dung đúng. `Lỗi`, `Đã hủy`, `Bỏ qua` cần đọc thông báo chi tiết đi kèm. Không phải lượt nào cũng đi qua tất cả model: ví dụ mô tả cảnh không chạy OCR.

### Kiểm tra riêng NLU

Trong ô **Kiểm tra NLU trực tiếp**, nhập lần lượt các câu “Bạn hãy đọc văn bản trước mặt tôi.”, “Mô tả cảnh vật phía trước.” và “Kết thúc phiên.”, rồi bấm **Gửi đến NLU**. Đây là lệnh gọi API NLU thật, không qua micro/ASR và không thực hiện hành động trên phiên điện thoại.

So sánh nhãn với yêu cầu: `READ_TEXT`, `DESCRIBE_SCENE`, `ANSWER_VISUAL_QUESTION`, `END_SESSION` hoặc `UNKNOWN`. Khi so sánh với lượt hỏi trên app, hãy nhập **đúng văn bản ASR đã trả ra**, rồi thử lại câu bạn định nói. Nếu câu định nói đúng nhãn nhưng văn bản ASR sai nhãn, kiểm tra thu âm/ASR trước. Nếu cả câu gõ rõ nghĩa cũng trả nhãn bất thường, xem `details` và kiểm tra API NLU. `UNKNOWN` là kết quả phân loại có thể xảy ra, không đồng nghĩa API mất kết nối.

### Bộ lọc và dữ liệu debug

- **Ẩn chi tiết quét vật cản**: bỏ chọn để xem cả các lượt Safety chạy liên tục.
- **Lọc phiên/lượt**: nhập mã phiên hoặc `#1`, `#2` theo mã lượt thực tế.
- **Tạm dừng**: tạm dừng cập nhật trên màn log để đọc; app và model vẫn chạy.
- **Xoá màn hình**: dọn phần hiển thị của trang, không đóng phiên hay dừng tác vụ.

Debug chứa lời nói và hình ảnh người dùng. Sự kiện nằm trong RAM, bị giới hạn số lượng và độ dài; gateway khởi động lại thì mất lịch sử. Đóng phiên sẽ xóa ảnh/audio của phiên, nhưng các sự kiện văn bản còn có thể nằm trong lịch sử RAM cho đến khi bị thay thế hoặc gateway dừng. Tắt `HINA_DEBUG` sau khi thử nếu không cần giữ dữ liệu gỡ lỗi.

## Xử lý lỗi khi chạy

| Hiện tượng | Cách kiểm tra và xử lý |
|---|---|
| `WinError 10048` / cổng đã được dùng | Không chạy thêm gateway/model cùng cổng. Kiểm tra tiến trình bằng lệnh bên dưới và thử `/health` của dịch vụ đang chạy. |
| PowerShell hiện `>>`, lỗi tại `&` hoặc `Unexpected token PS` | Bấm `Ctrl+C`, dán lại riêng phần lệnh; bỏ dấu nhắc và log đã sao chép. Tham số đúng là `--workers 1`, có khoảng trắng. |
| ADB hiện `unauthorized` | Mở khóa điện thoại và bấm Cho phép gỡ lỗi USB. |
| ADB không có thiết bị / `offline` | Kiểm tra cáp truyền dữ liệu, cổng USB và quyền gỡ lỗi; rút/cắm lại, đợi dòng `device`, rồi chạy lại `adb reverse`. |
| App mất server sau khi cắm lại | Kiểm tra gateway `/health`, ADB và `reverse --list`. Bản USB cần chuyển tiếp cổng 8000. |
| Gateway khỏe nhưng AI lỗi | Kiểm tra cả bảy cổng model. Xem cửa sổ model báo lỗi và dòng lỗi tương ứng trên debug; gateway khỏe chưa đủ. |
| Model trả 503 hoặc vẫn đang nạp | Đợi warmup; kiểm tra tải trọng số, thư viện và RAM. Sau khi sửa mã/cấu hình model, khởi động lại dịch vụ đó. |
| `/debug` trả 404 | Kiểm tra `HINA_DEBUG=true`, khởi động lại gateway và truy cập bằng `127.0.0.1` ngay trên laptop server. |
| NLU thường trả `UNKNOWN` | Nghe bản thu, đọc đầu ra ASR, rồi kiểm tra cùng văn bản bằng ô NLU trực tiếp. |
| Đang ghi âm đã tự gửi | Kiểm tra đã bắt đầu bằng nút hay VAD; VAD tự gửi sau im lặng. Cả hai đều giới hạn tổng bản thu 10 giây. |
| AI phản hồi chậm | Xem thời gian từng khối; chờ nạp model trước khi hỏi. Máy RAM khoảng 8 GB dễ chậm khi đồng thời build Flutter hoặc chạy nhiều ứng dụng. |
| Phiên tự dừng | Đọc dòng hủy/ngắt kết nối và `reason`; kiểm tra USB, app xuống nền, timeout hoặc xác nhận kết thúc. |
| Điện thoại không mở được health qua Wi-Fi | Kiểm tra gateway bind `0.0.0.0`, đúng IPv4, firewall và mạng có chặn thiết bị liên lạc với nhau không; xem hướng dẫn mobile. |

Xem tiến trình đang nghe cổng 8000; đổi cổng trong lệnh nếu cần kiểm tra model:

```powershell
Get-NetTCPConnection -LocalPort 8000 -State Listen -ErrorAction SilentlyContinue |
    Select-Object LocalAddress, LocalPort, OwningProcess
```

Dùng `Get-Process -Id <OwningProcess>` với số PID nhận được để nhận diện tiến trình. Chỉ dừng dịch vụ Hina mà bạn đã xác định, ưu tiên `Ctrl+C` trong cửa sổ đã khởi chạy.

## Giới hạn cần biết

- SmolVLM-256M hiện dùng prompt tiếng Anh và đã trả lời tiếng Anh trong lượt chạy thật. Thử yêu cầu tiếng Việt chưa cho kết quả tiếng Việt phù hợp; model này chưa đáp ứng được yêu cầu trả lời tiếng Việt chính xác.
- Chưa có depth thật. Safety dùng tỷ lệ diện tích bbox và chỉ phát warning khi không biết khoảng cách; không suy ra số mét, tốc độ tiếp cận hay khẳng định đường đi an toàn. YOLO COCO không tự có lớp ổ gà/cầu thang/cột điện.
- Phiên lưu trong RAM, giới hạn số lượng/thời gian, phù hợp một gateway process; không chạy nhiều worker gateway khi chưa có kho phiên dùng chung.
- `/sessions` là phiên ẩn danh, không phải tài khoản; cần kiểm soát truy cập/quota tại reverse proxy trước khi cung cấp công khai. HTTPS/WSS phải được thiết lập tại proxy khi triển khai ngoài môi trường dev.
- `HINA_DEBUG=true` mở trang `/debug` có ảnh và lời nói, chỉ truy cập qua địa chỉ loopback trên máy server.
- Chưa xác minh độ chính xác trên điện thoại thật và tình huống di chuyển. Giấy phép model/dataset cần được kiểm tra trước khi phân phối; MMS-TTS có điều kiện phi thương mại.
