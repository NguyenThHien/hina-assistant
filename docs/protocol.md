# Giao thức Mobile ↔ Server

## Quản lý phiên và kết nối

Trước phiên, `GET /readiness` trả khả năng tiếp nhận và cấu hình công khai. App kiểm tra định kỳ mặc định 5 giây. Trước phiên máy chủ chưa thấy ảnh nào nên không trả `safety_available`; App không nói gì về cảnh báo cho đến `SESSION_ACTIVE`.

`POST /sessions` nhận `{request_id,config:{safety_enabled}}`. Cùng mã/cấu hình trả cùng phiên; cùng mã khác cấu hình bị từ chối. Phiên bắt đầu ở `WAITING_CONNECTION`. WebSocket xác thực trả `SESSION_CONNECTED` với `connection_id`, chuyển sang `WAITING_ACTIVATION`.

App gửi ảnh TIMED_IMAGE mới rồi `SESSION_READY` với `connection_id` và `audio` base64 PCM16 lấy từ micro. `SESSION_CONNECTED` có `server_time_ms` (Unix mili giây): App quy đổi thời điểm ảnh sang đồng hồ Server bằng mốc này, thời gian đơn điệu từ lúc nhận và tuổi ảnh tại App; không gán thời điểm gửi thay cho thời điểm chụp. Mỗi socket mới lấy lại mốc. Server kiểm tra dữ liệu và, nếu người dùng bật, kiểm tra Safety thực sự. `SESSION_ACTIVE` xác nhận phiên `ACTIVE` kèm `safety_enabled`, `safety_available`. Dữ liệu không đạt trả `SESSION_TEST_FAILED` kèm `connection_id`, `code`, `message` tiếng Việt. Mã lỗi gồm `INVALID_AUDIO`, `IMAGE_MISSING`, `IMAGE_STALE`, `IMAGE_CLOCK_MISMATCH`, `INVALID_STATE`. Độ sáng ảnh không được dùng để kết luận camera bị che hoặc chặn toàn bộ phiên; chất lượng ảnh được kiểm tra tại chức năng sử dụng. Chưa ACTIVE không nhận audio nghiệp vụ. App có thể đọc `GET /sessions/{id}` có Bearer để xác nhận trạng thái.

Heartbeat mặc định 2 giây khi bật Safety, 10 giây khi tắt; `pong` có trạng thái phiên/Safety và tuổi ảnh. Không có pong trong 5 giây thì App khôi phục kết nối. Mất socket giữ phiên ở `INTERRUPTED` tối đa 180 giây, hủy công việc/dữ liệu của kết nối cũ. Kết nối lại cấp mã mới, cần kích hoạt lại bằng dữ liệu mới; socket cũ không được thay đổi trạng thái socket mới. `DELETE /sessions/{id}` kết thúc ngay và thu hồi tài nguyên.

Khi Safety đang tắt, audio trả lời câu hỏi bật cảnh báo có mã mới và được gửi sau `request_context` với `purpose=SAFETY_ENABLE`. Server chỉ chạy ASR xác nhận, trả `SAFETY_CHOICE_RESULT` với `choice=YES/NO/UNKNOWN`; không tạo tác vụ NLU. App hỏi tối đa hai lần, 8 giây mỗi lần; im lặng không tự bật.

Các mốc thời gian và dung lượng dưới đây là mặc định; có thể đổi bằng các biến `HINA_` trong [cấu hình](../server/.env.example).

## Điều phối nhiều yêu cầu

Mỗi yêu cầu nghiệp vụ có `session_id`, `request_id` tăng dần và `request_seq` do server cấp. Gửi lại cùng mã/cùng audio chỉ trả `REQUEST_STATE`; khác dữ liệu trả `REQUEST_ID_CONFLICT`. Worker từng module có hàng đợi ưu tiên riêng, giới hạn số lượng và thời gian chờ; Safety và ASR xác nhận không chờ worker nghiệp vụ.

Mỗi phiên xử lý một yêu cầu một lúc. Trong khi yêu cầu trước chưa trả kết quả, server trả lỗi `REQUEST_BUSY` cho yêu cầu mới. Khi App đang đọc câu trả lời mà người dùng hỏi câu mới, server coi câu cũ đã xong.

```json
{"type":"request_context","request_id":14,"parent_request_id":12,"confirmation_id":"confirmation-token"}
{"type":"RESPONSE_COMPLETED","request_id":12}
{"type":"RESPONSE_FAILED","request_id":12}
{"type":"RESPONSE_STATUS","request_id":12,"state":"PLAYING"}
{"type":"RESPONSE_SYNC_REQUEST"}
{"type":"SAFETY_ACK","alert_id":"1","state":"PLAYING"}
{"type":"SAFETY_ENABLED","enabled":false}
```

`parent_request_id` chỉ dùng cho câu làm rõ NLU. Các cụm “cái đó”, “vật đó”, “vừa tìm”, “vừa đọc”, “kết quả trước” dùng đối tượng duy nhất của yêu cầu ngay trước; thiếu hoặc mơ hồ thì NLU hỏi lại. Ảnh cũ không dùng lại làm ảnh hiện tại.

Kết quả `result` có `session_id`, `request_seq`, `expires_at`, và tùy chọn `parts` gồm `{text,expires_at}` để giữ phần độc lập khi phần ảnh đã cũ. Server giữ phản hồi sau đến khi App báo `RESPONSE_COMPLETED` hoặc `RESPONSE_FAILED` của phản hồi trước. App loại trùng/hủy/sai phiên; nhận sai thứ tự thì gửi đồng bộ. Server trả `RESPONSE_SYNC` với `expected_request_id`/`expected_request_seq` để xác nhận đầu hàng đợi.

Sau thời gian đọc dự kiến + 3 giây chưa có ACK, server gửi `RESPONSE_STATUS_REQUEST`; trạng thái `PLAYING`/`PAUSED` tiếp tục chờ, `COMPLETED`/`FAILED` chuyển lượt. Sau 2 giây chưa xác định được trạng thái, tiếp tục đồng bộ và không tự phát yêu cầu kế tiếp.

## Phiên

`POST /sessions` → `201 {session_id,token,expires_in,client_policy}`. `client_policy` chỉ chứa ngưỡng công khai trong `ProcessingLimits`, không có khóa API. JWT HS256 chứa `sid`, `exp`. `DELETE /sessions/{id}` cần Bearer token khớp phiên. `GET /health` chỉ xác nhận gateway hoạt động.

WSS `/ws` cần header `Authorization: Bearer <token>`. Phiên sai/hết hạn/đã xóa đóng 1008. Kết thúc đóng 1000. Gateway giữ phiên gián đoạn và hủy tác vụ khi socket đóng; kiểm tra quyền sở hữu phiên với mỗi message và sau các bước chờ của quá trình bắt tay. Nhịp ping áp dụng theo cấu hình Safety ở trên; không có message quá `HINA_SOCKET_IDLE_TIMEOUT_S` thì server đóng kết nối.

## Khung binary

`[1 byte kind][4 byte request_id big-endian][payload]`, tối đa 5 MiB.

| kind | Hướng | Nội dung |
|---|---|---|
| 1 AUDIO | client → server | PCM16 mono 16 kHz hoặc WAV tương đương, không rỗng, tối đa 10 giây; id dương tăng dần |
| 2 IMAGE | client → server | JPEG; id 0 cho Safety, id dương gắn ảnh vào lượt hỏi tương ứng |
| 3 TTS | server → client | WAV PCM16 được kiểm tra trước khi gửi, ngay trước result cùng id |
| 4 TIMED_IMAGE | client → server | 8 byte Unix milliseconds big-endian rồi JPEG; bắt buộc cho luồng ảnh mới và Safety |

Gateway chuẩn hóa ảnh và chỉ giữ ảnh mới nhất có timestamp. Sau NLU, tác vụ ảnh kiểm tra tuổi ảnh tối đa 1 giây, chờ ảnh mới tối đa 2 giây. IMAGE kiểu cũ vẫn giải mã được nhưng không thay thế khung có timestamp cho nghiệp vụ mới. Audio là PCM16 mono 16 kHz hoặc WAV phù hợp, không chấp nhận văn bản thay audio.

## Điều khiển JSON

Client gửi:

```json
{"type":"ping"}
{"type":"cancel","request_id":12}
{"type":"confirm_end","confirmed":true}
```

Server gửi:

```json
{"type":"pong"}
{"type":"AUDIO_RECEIVED","request_id":12}
{"type":"cancelled","request_id":12}
{"type":"result","request_id":12,"intent":"READ_TEXT","text":"...","confirmation_required":false}
{"type":"alert","alert_id":"1","track_id":"1","track_ids":["1"],"hazard_type":"person","risk_level":"HIGH","position":"ahead","alert_text":"Cảnh báo, có vật cản phía trước.","timestamp":1730000000,"expires_at":1730000002}
{"type":"alert_clear","track_id":"1"}
{"type":"SAFETY_UNAVAILABLE","available":false,"message":"Chức năng cảnh báo đang tạm thời gián đoạn."}
{"type":"error","code":"INVALID_AUDIO","request_id":12,"message":"Thông báo hướng dẫn tiếng Việt"}
{"type":"session_ended"}
```

Safety dùng `track_id` theo đối tượng và `alert_id` theo lần cảnh báo. App kiểm tra hạn dùng, ưu tiên HIGH, đọc nội dung tiếng Việt đã cung cấp, rung và dùng tín hiệu đóng gói. Khi bắt đầu phát, gửi `SAFETY_ACK` với `alert_id`; server gửi lại tối đa một lần cùng mã sau 300 ms chưa ACK, nếu còn hiệu lực. Không có dữ liệu đo khoảng cách nên server không gửi số mét hoặc hướng né tránh. Nhắc lại HIGH mặc định 2 giây, MEDIUM 5 giây; MEDIUM cần hai khung liên tiếp.

## Nhận dạng giọng nói

Server gửi `AUDIO_RECEIVED` trước khi kiểm tra audio. App chờ tối đa 2 giây sau
khi gửi khung audio; nếu socket còn hoạt động nhưng không có ACK cùng request_id,
app hủy lượt, đọc “Không thể gửi yêu cầu. Bạn vui lòng nói lại.” rồi nghe lại.

Server kiểm tra và bọc PCM thành WAV trong tối đa 1 giây. ASR gọi Deepgram Nova-3
tiếng Việt với hạn chờ tổng 5 giây; chỉ đưa văn bản không rỗng và confidence trực
tiếp lớn hơn 0,8 vào NLU. Lỗi luôn có `request_id` tương ứng:

| Mã lỗi | Lời nhắc app đọc trước khi nghe lại |
|---|---|
| `INVALID_AUDIO` | Không thể xử lý âm thanh. Bạn vui lòng nói lại. |
| `ASR_UNAVAILABLE`, `ASR_PROCESSING_ERROR`, `ASR_TIMEOUT` | Hina tạm thời không thể nhận dạng giọng nói. Bạn vui lòng thử lại sau. |
| `ASR_EMPTY_RESULT`, `ASR_LOW_CONFIDENCE`, `ASR_INVALID_CONFIDENCE` | Hina chưa nghe rõ yêu cầu của bạn. Bạn vui lòng nói lại. |

Confidence thiếu, không phải số hữu hạn trong [0, 1], hoặc sai kiểu được coi là
không hợp lệ. Confidence đúng bằng 0,8 bị từ chối. ACK/kết quả của lượt đã hủy bị
bỏ qua; mất kết nối đi theo quy trình kết thúc và mở lại phiên hiện có.

## Xử lý ngôn ngữ tự nhiên

DeepSeek trả JSON theo schema nghiêm ngặt trong tối đa 3 giây. Gateway kiểm tra
đủ trường, mã yêu cầu, enum, scope và điểm hữu hạn trong [0,1]. Điểm NLU do model
tự đánh giá, không phải xác suất đúng được hiệu chuẩn.

```json
{"request_id":12,"intents":[{"intent":"READ_TEXT","intent_confidence":0.95,"scope":"OBJECT","target_obj":"hộp sữa","target_confidence":0.9,"target_status":"IDENTIFIED","query":"Đọc chữ trên hộp sữa"}]}
```

| Intent | Scope | Xử lý |
|---|---|---|
| READ_TEXT | FULL_IMAGE / OBJECT | Tìm/cắt đối tượng rồi OCR; thiếu, mơ hồ hoặc không tìm thấy thì báo đúng lỗi, không đọc toàn ảnh thay thế |
| OBJECT_QUERY | OBJECT | Tìm đồ vật và vị trí tương đối; không suy đoán khoảng cách |
| DESCRIBE_SCENE | SCENE | Mô tả ảnh |
| SCENE_QA | SCENE | Hỏi đáp về cảnh |
| DETAIL_QA | FULL_IMAGE / OBJECT | Hỏi chi tiết ảnh hoặc đối tượng |
| GENERAL_QA | NONE | Hỏi đáp văn bản qua API |
| UNKNOWN | NONE | Hỏi lại hoặc thông báo chưa hỗ trợ |

Ngưỡng ý định và đối tượng là ≥0,8. Không cần đối tượng dùng null và NO_TARGET;
thiếu/mơ hồ dùng MISSING/AMBIGUOUS; ứng viên điểm thấp dùng CANDIDATE.
USER_CONFIRMED/IMPLICIT_ACCEPTED chỉ do server đặt, không chấp nhận từ API và không
sửa điểm model. Kết quả cuối bổ sung `intents` là kế hoạch đã kiểm tra; nhiều tác vụ
dùng `intent:MULTI_INTENT`.

Server hỏi lại tối đa hai vòng, bằng INTENT_CLARIFICATION_REQUIRED,
TARGET_CONFIRMATION_REQUIRED hoặc TARGET_CLARIFICATION_REQUIRED:

```json
{"type":"TARGET_CONFIRMATION_REQUIRED","request_id":12,"prompt_id":1,"message":"Bạn muốn hỏi về hộp sữa phải không?","target_obj":"hộp sữa"}
```

App đọc câu hỏi xong mới nghe và chờ bắt đầu nói tối đa 5 giây, không tính thời gian cảnh báo. Audio trả lời có `request_id` mới tăng dần; gửi `request_context` trước audio với `parent_request_id` gốc và `confirmation_id` nhận từ câu hỏi. Kết quả cuối vẫn thuộc mã yêu cầu gốc. Tác vụ ảnh lấy ảnh mới sau khi làm rõ. Hết hạn app gửi control khớp id và vòng hỏi:

```json
{"type":"CONFIRMATION_TIMEOUT","request_id":12,"prompt_id":1}
{"type":"CLARIFICATION_TIMEOUT","request_id":12,"prompt_id":2}
```

Xác nhận rõ đặt USER_CONFIRMED. Im lặng chỉ được IMPLICIT_ACCEPTED cho mẫu đọc/tìm
đồ vật thông thường trong danh sách cho phép; các yêu cầu còn lại cần xác nhận,
gồm sức khỏe, an toàn và thông tin quan trọng. Control sai vòng bị từ chối.
Cancel, lỗi cuối lượt và đóng socket giải phóng hội thoại.

Nếu chỉ làm được một phần độc lập, server gửi
`{"type":"NLU_PARTIAL_RESULT","request_id":12,"message":"..."}` nêu phần xử lý và
phần cần nói lại. App đọc thông báo và vẫn chờ kết quả cuối.

| Mã lỗi | Lời nhắc app đọc trước khi nghe lại |
|---|---|
| NLU_UNAVAILABLE / NLU_PROCESSING_ERROR / NLU_TIMEOUT | Hina tạm thời không thể xử lý yêu cầu. Bạn vui lòng thử lại sau. |
| NLU_INVALID_RESULT | Hina không thể xử lý yêu cầu vừa rồi. Bạn vui lòng nói lại. |
| NLU_CLARIFICATION_FAILED | Hina chưa hiểu rõ yêu cầu của bạn. Bạn vui lòng đưa ra yêu cầu mới. |
| TARGET_CLARIFICATION_FAILED | Hina chưa xác định được đồ vật bạn muốn hỏi. Bạn vui lòng đưa ra yêu cầu mới. |
| UNSUPPORTED_INTENT | Hina chưa hỗ trợ yêu cầu này. Bạn vui lòng đưa ra yêu cầu khác. |

## Tổng hợp giọng nói

Server gọi TTS API theo `TTS_MODEL` và `VOICE_ID` trong `.env`, giới hạn tổng thời
gian xử lý 3 giây. WAV phải có dữ liệu PCM16 hoàn chỉnh, giải mã được và không quá
5 MiB. Nếu hợp lệ, server gửi khung binary TTS rồi result cùng request_id.
Nếu dịch vụ lỗi, quá hạn, dữ liệu rỗng/sai/cắt cụt hoặc văn bản vượt giới hạn,
server giữ nguyên văn bản và gửi trước result:

```json
{"type":"TTS_FALLBACK","request_id":12,"text":"Nội dung gốc.","message":"Hina sẽ đọc nội dung bằng giọng nói trên thiết bị."}
```

App dùng TTS thiết bị, tránh đọc hai lần khi nhận cả fallback và result. Khi không
giải mã được audio, app gửi:

```json
{"type":"AUDIO_DECODE_ERROR","request_id":12}
```

Server trả TTS_FALLBACK cho kết quả gần nhất trong chính kết nối đó. Mã sai, sai
kiểu, đã hủy hoặc đã thay thế bị từ chối. Chỉ lưu một văn bản hiện tại trong RAM,
xóa khi hủy, yêu cầu mới, kết thúc hoặc ngắt kết nối; không truy xuất chéo phiên.

Nếu TTS thiết bị lỗi, app dừng đọc, giữ văn bản trên giao diện có hỗ trợ TalkBack,
rung và phát bản ghi lưu sẵn “Hina không thể phát nội dung phản hồi bằng giọng
nói.” Nếu không phát âm thanh được, app dừng, rung và hiển thị thông báo tiếng Việt.

## Kết thúc phiên

Nút Kết thúc dừng ngay phiên ở App, gửi `DELETE /sessions/{id}` và thu hồi thiết bị; không hỏi xác nhận. Câu “Hina kết thúc” được máy chủ nhận ra sau khi chép lời và đóng phiên ngay.

Câu “kết thúc” (không kèm tên Hina) làm server hỏi lại; App trả lời bằng giọng nói hoặc gửi `confirm_end` (`request_id:0`). Nút Kết thúc dùng HTTP DELETE. `END_SESSION` là điều khiển phiên riêng, không thuộc bảy intent của NLU.

Kết thúc qua nhánh xác nhận gửi result END cuối (`confirmation_required:false`), `session_ended`, đóng socket. Cancel chỉ hủy lượt được chỉ định, giữ phiên và Safety. Lỗi ASR/NLU/OCR/VLM trả hướng dẫn thử lại; lỗi TTS giữ nguyên text. Deadline toàn lượt áp dụng cả TTS; timeout/hủy đóng lượt gọi HTTP tới API và bỏ kết quả muộn. Việc nhà cung cấp dừng inference sau khi hủy phụ thuộc dịch vụ API.
