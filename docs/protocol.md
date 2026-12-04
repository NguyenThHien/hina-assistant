# Giao thức Mobile ↔ Server

## Phiên

`POST /sessions` → `201 {session_id,token,expires_in}`. JWT HS256 chứa `sid`, `exp`. `DELETE /sessions/{id}` cần Bearer token khớp phiên. `GET /health` chỉ xác nhận gateway hoạt động, không chứng minh mọi model đang sẵn sàng.

WSS `/ws` cần header `Authorization: Bearer <token>`. Phiên sai/hết hạn/đã xóa đóng 1008. Kết thúc đã xác nhận đóng 1000. Gateway xóa phiên và hủy tác vụ khi socket đóng; kiểm tra phiên lại với mỗi message. Client gửi JSON ping mỗi 10 giây; không có message quá `HINA_SOCKET_IDLE_TIMEOUT_S` thì server đóng kết nối.

## Khung binary

`[1 byte kind][4 byte request_id big-endian][payload]`, tối đa 5 MiB.

| kind | Hướng | Nội dung |
|---|---|---|
| 1 AUDIO | client → server | PCM16 mono 16 kHz hoặc WAV tương đương, không rỗng, tối đa 10 giây; id dương tăng dần |
| 2 IMAGE | client → server | JPEG; id 0 cho Safety, id dương gắn ảnh vào lượt hỏi tương ứng |
| 3 TTS | server → client | WAV/MP3 gửi ngay trước result cùng id; bỏ qua nếu TTS lỗi để điện thoại đọc text |

Gateway chuẩn hóa/kiểm tra ảnh trước khi đưa vào model. Mỗi socket chỉ có một lượt hỏi đang chạy; lượt mới khi đang bận nhận lỗi. Nếu chưa có ảnh gắn lượt, dùng frame mới nhất. Audio luôn phải là PCM16 mono 16 kHz hoặc WAV phù hợp, không chấp nhận văn bản thay cho âm thanh.

## Điều khiển JSON

Client gửi:

```json
{"type":"ping"}
{"type":"cancel","request_id":12}
{"type":"end_session"}
{"type":"confirm_end","confirmed":true}
```

Server gửi:

```json
{"type":"pong"}
{"type":"cancelled","request_id":12}
{"type":"result","request_id":12,"intent":"READ_TEXT","intent_id":1,"text":"...","confirmation_required":false,"warning":"thông báo tùy chọn"}
{"type":"alert","event_id":"1","level":"warning","label":"person","direction":"ahead"}
{"type":"alert_clear"}
{"type":"safety_status","available":false,"message":"Quét vật cản đang gián đoạn..."}
{"type":"error","code":"INVALID_AUDIO","request_id":12,"message":"Thông báo hướng dẫn tiếng Việt"}
{"type":"session_ended"}
```

`distance_m` chỉ có khi biết khoảng cách. `event_id` ổn định cho một tình huống nguy hiểm; server chỉ phát khi tình huống thay đổi, reset sau số frame không có cảnh báo được cấu hình. Mobile không đặt lại ba lần lặp theo từng frame.

## Intent và kết thúc

NLU ngoài nhận `{"text":"..."}`, trả `label`, `label_id`, `target_obj` nullable cùng metadata. Gateway xác minh nhãn và giữ target.

| Intent | id | Xử lý |
|---|---|---|
| READ_TEXT | 1 | Tìm/cắt target nếu có → phát hiện dòng chữ → OCR; không thấy target thì fallback toàn ảnh |
| DESCRIBE_SCENE | 2 | Captioning; có target thì yêu cầu mô tả mục tiêu |
| ANSWER_VISUAL_QUESTION | 3 | VQA với câu hỏi nhận từ ASR |
| END_SESSION | 4 | Hỏi xác nhận, giữ phiên/Safety hoạt động |
| UNKNOWN | 5 | Hỏi người dùng nói lại |

Nhận END lần đầu: `confirmation_required:true`, chưa đóng socket. Người dùng trả lời rõ “đồng ý/xác nhận” hoặc `confirm_end:true` mới kết thúc. “không/tiếp tục” trả `CONTINUE_SESSION`. Câu chưa rõ tiếp tục hỏi xác nhận. Control confirm không có yêu cầu đang chờ bị từ chối. Kết quả control dùng `request_id:0`; kết quả lượt nói giữ id lượt đó.

Kết thúc xác nhận gửi result END cuối (`confirmation_required:false`), `session_ended`, đóng socket. Cancel chỉ hủy lượt được chỉ định, giữ phiên và Safety. Lỗi ASR/NLU/OCR/VLM trả hướng dẫn thử lại; lỗi TTS giữ nguyên text. Deadline toàn lượt áp dụng cả TTS; timeout/hủy lan xuống HTTP model, model service dừng worker đang inference.
