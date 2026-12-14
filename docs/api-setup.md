# API và cấu hình Hina

Mọi khóa đặt trong `server/.env`, không đặt trong Flutter hay Git. Không cần cài Torch, PaddleOCR, VietOCR, YOLO hoặc SmolVLM local. Sao chép `.env.example` khi chưa có `.env`; không ghi đè file khóa hiện có.

| Khối | API được tích hợp | Biến môi trường |
|---|---|---|
| ASR | Deepgram Nova-3, tiếng Việt, confidence trực tiếp | `DEEPGRAM_API_KEY` |
| NLU | DeepSeek qua endpoint OpenAI của DeepInfra | `DEEPINFRA_API_KEY`, `BASE_URL`, `NLU_MODEL` |
| OCR | DeepSeek trên DeepInfra (model nhìn ảnh), đọc nguyên văn từng dòng | `DEEPINFRA_API_KEY`, `HINA_OCR_MODEL` (trống thì dùng `NLU_MODEL`) |
| Tìm vật theo tên/đặc điểm | Roboflow SAM 3 Concept Segmentation, confidence trực tiếp; DeepSeek dịch mô tả sang tiếng Anh | `ROBOFLOW_API_KEY`, `HINA_DETECTION_API_URL` |
| Liệt kê vật trong ảnh | Roboflow Detection, mặc định `coco/40` | `ROBOFLOW_API_KEY`, `HINA_DETECTION_MODEL_ID` |
| Mô tả và hỏi đáp ảnh | Qwen VL qua DeepInfra, JSON có trạng thái và giới hạn | `DEEPINFRA_API_KEY`, `IMAGE_MODEL` |
| Hỏi đáp kiến thức | DeepSeek qua DeepInfra, JSON có trạng thái | `DEEPINFRA_API_KEY`, `NLU_MODEL` |
| TTS | Model và giọng DeepInfra đã cấu hình | `DEEPINFRA_API_KEY`, `TTS_MODEL`, `VOICE_ID` |
| Safety | Endpoint Roboflow Detection riêng, model có các lớp nguy cơ cần hỗ trợ | `ROBOFLOW_API_KEY`, `HINA_SAFETY_API_URL`, `HINA_SAFETY_MODEL_ID` |

`BASE_URL` mặc định `https://api.deepinfra.com`; code tự nối đường dẫn API. `HINA_DETECTION_API_URL` mặc định `https://serverless.roboflow.com`. Khóa chưa điền làm khối tương ứng trả lỗi nghiệp vụ; không dùng model cũ hoặc bịa kết quả thay thế.

## 1. Giữ các khóa hiện có

Giữ `DEEPGRAM_API_KEY`, `DEEPINFRA_API_KEY`, `NLU_MODEL`, `TTS_MODEL` và `VOICE_ID` trong `.env`. Model NLU là model văn bản. Điền riêng:

```dotenv
IMAGE_MODEL=Qwen/Qwen3-VL-30B-A3B-Instruct
```

Model phải hỗ trợ ảnh và định dạng JSON được yêu cầu; kiểm tra quyền sử dụng model trong tài khoản. [Tài liệu Qwen VL trên DeepInfra](https://deepinfra.com/Qwen/Qwen3-VL-30B-A3B-Instruct/api).

`HINA_JWT_SECRET` dùng ký token phiên, ít nhất 32 ký tự ngẫu nhiên. Sinh một lần rồi giữ riêng trong `.env`:

```powershell
python -c "import secrets; print(secrets.token_urlsafe(48))"
```

## 2. Đọc chữ

Không cần khóa riêng: server gửi ảnh cho model DeepSeek trên DeepInfra. Model không trả tọa độ và điểm tin cậy; dòng không đọc chắc được báo là "Đoạn chữ không đọc rõ".

## 3. Bổ sung Roboflow cho Detection

1. Tạo workspace Roboflow và lấy private API key trong phần API Keys; kiểm tra quyền và credits cho Hosted API/SAM 3.
2. Điền `ROBOFLOW_API_KEY` trong `.env`.
3. Giữ `HINA_DETECTION_API_URL=https://serverless.roboflow.com` và `HINA_DETECTION_MODEL_ID=coco/40` để thử nhận diện vật thông dụng.
4. Thử yêu cầu có tên và đặc điểm, ví dụ “đọc chữ trên chai màu đỏ”. Server dịch mô tả sang tiếng Anh rồi gọi `/sam3/concept_segment` trong cùng hạn Detection. Nhiều vật phù hợp sẽ yêu cầu làm rõ; không tìm thấy thì không tự OCR toàn ảnh.

Model danh mục COCO không nhận được mọi loại đồ vật. Cầu thang, hố, ổ gà và vật cản chuyên biệt cần model được huấn luyện/kiểm chứng cho các lớp đó. [SAM 3](https://docs.roboflow.com/models/supported-models/sam3), [Hosted API](https://docs.roboflow.com/guides/run-model-serverless-api).

## 4. Endpoint riêng cho Safety

Điền URL và model ID của endpoint Roboflow tương thích Detection API:

```dotenv
HINA_SAFETY_API_URL=https://serverless.roboflow.com
HINA_SAFETY_MODEL_ID=
HINA_SAFETY_FRAME_TIMEOUT_S=0.3
HINA_SAFETY_TARGET_FPS=5
```

Model ID có dạng `project/version`, được phép dùng với khóa ở trên. Để trống model ID khi chưa chọn; server báo Safety không khả dụng, không giả vờ đã giám sát. Endpoint dùng POST ảnh base64 và trả `predictions` với `class`, `confidence`, `x`, `y`, `width`, `height`, kèm kích thước `image`.

Hosted serverless qua Internet có thể vượt 300 ms; không có bảo đảm đáp ứng 5 FPS. Cần endpoint inference dành riêng gần server và đo cả thời gian camera, mạng, giải mã, API. Server bỏ ảnh quá 0,5 giây, chỉ giữ ảnh mới nhất và báo trạng thái suy giảm/không khả dụng. Nhãn trong `HINA_SAFETY_HAZARD_LABELS` phải khớp nhãn model. Logic vùng ảnh và tracking hiện tại là heuristic; không thay thế đánh giá chuyên biệt về độ sâu, chuyển động, khả năng va chạm hay an toàn khi đi đường.

## 5. Chỉnh ngưỡng và thời gian

`server/src/hina/core/settings.py` là nơi định nghĩa chung; tất cả trường trong `ProcessingLimits` có biến `HINA_<TÊN_TRƯỜNG_IN_HOA>` và đã liệt kê trong `.env.example`. Thay `.env`, khởi động lại server và mở lại phiên App để nhận cấu hình công khai mới. Khóa không nằm trong `client_policy`.

| Nhóm | Biến tiêu biểu | Mặc định PDF |
|---|---|---|
| Tin cậy | `HINA_ASR_MIN_CONFIDENCE` | ASR phải **lớn hơn** 0.8 |
| Tin cậy | `HINA_NLU_MIN_CONFIDENCE`, `HINA_TARGET_MIN_CONFIDENCE`, `HINA_DETECTION_MIN_CONFIDENCE`, `HINA_OCR_MIN_CONFIDENCE` | Các khối tương ứng **từ** 0.8 |
| Audio | `HINA_AUDIO_RECEIPT_TIMEOUT_S`, `HINA_AUDIO_PREPROCESS_TIMEOUT_S`, `HINA_ASR_TIMEOUT_S` | 2 / 1 / 5 giây |
| NLU / TTS | `HINA_NLU_TIMEOUT_S`, `HINA_TTS_TIMEOUT_S` | 3 / 3 giây |
| Ảnh | `HINA_IMAGE_MAX_AGE_S`, `HINA_IMAGE_WAIT_TIMEOUT_S` | 1 / 2 giây |
| Thị giác | `HINA_DETECTOR_TIMEOUT_S`, `HINA_OCR_TIMEOUT_S`, `HINA_VLM_TIMEOUT_S` | 3 / 5 / 5 giây |
| Làm rõ | `HINA_CLARIFICATION_TIMEOUT_S`, `HINA_CLARIFICATION_MAX_ROUNDS` | 5 giây / 2 lượt |
| Hàng đợi | `HINA_QUEUE_MAX_REQUESTS`, `HINA_QUEUE_WAIT_TIMEOUT_S`, `HINA_MODULE_CONCURRENCY` | 8 / 30 giây / 1 mỗi module |
| Safety | `HINA_SAFETY_ACK_TIMEOUT_S`, `HINA_SAFETY_HIGH_REPEAT_S`, `HINA_SAFETY_MEDIUM_REPEAT_S` | 0.3 / 2 / 5 giây |

Giới hạn API và ngưỡng confidence có ý nghĩa khác nhau: confidence trực tiếp của model vẫn không bảo đảm đúng 80% trên dữ liệu thực tế. Điểm NLU là tự đánh giá như đã thống nhất. Cần bộ ảnh/giọng nói tiếng Việt thực tế để chọn lại ngưỡng. Đồng hồ điện thoại và server cần đồng bộ vì ảnh và cảnh báo có timestamp/hạn dùng.

## Kiểm tra sau khi điền khóa

Các client chuẩn hóa dữ liệu API trước khi điều phối:

```json
{"regions":[{"text":"Nội dung chữ","confidence":0.95,"box":[0.1,0.1,0.5,0.2],"order":0,"break_after":"SPACE"}]}
```

OCR chỉ có hai mức: dòng đọc được và dòng không đọc rõ. Detection chuẩn hóa thành `{label,confidence,box}` với box `[x1,y1,x2,y2]` trong `[0,1]`; SAM 3 hợp nhất các đa giác của cùng một instance, không gộp nhiều đồ vật. Confidence là điểm do Detection trả. Các đầu ra này nằm bên trong server; App nhận nội dung tiếng Việt hoặc thông báo làm rõ/lỗi.

```json
{"status":"SUCCESS","target_status":"NO_TARGET","answer_status":"ANSWERED","description":"","answer":"Có một chiếc ghế bên trái.","limitations":[]}
{"status":"SUCCESS","response_text":"Một tuần có bảy ngày."}
```

Dòng đầu là VQA. CAPTION dùng cùng schema, điền `description`, để `answer` rỗng và `answer_status=NOT_APPLICABLE`. Dòng sau là kiến thức chung. Đầu ra không đúng cấu trúc, trống hoặc sai trạng thái bị loại; không đọc nguyên phản hồi lỗi của nhà cung cấp cho người dùng.

Chạy server, bật debug trong môi trường riêng rồi thử lần lượt: ASR → NLU; đọc toàn ảnh; đọc một vật có nhiều ứng viên; tìm vật; mô tả ảnh; hỏi ảnh; câu hỏi không liên quan ảnh; TTS. Ngắt mạng hoặc dùng timeout thấp để thử nhánh lỗi và TTS cục bộ. Thử hai yêu cầu liên tiếp, xác nhận có/không, kiểm tra mỗi phản hồi chỉ chuyển lượt khi App báo hoàn tất/thất bại.

Safety cần thử trên điện thoại thật: tuổi ảnh, FPS thực tế, độ trễ API, ACK/gửi lại, cảnh báo hết hạn, tắt/bật và loa/TTS hỏng. Chỉ kiểm thử mô phỏng không đủ để nghiệm thu cảnh báo nguy hiểm.
