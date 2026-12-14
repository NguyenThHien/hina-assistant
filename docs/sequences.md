# Sơ đồ tuần tự theo chức năng

Mỗi ô trong sơ đồ là một lớp, mỗi lớp nằm trong một tệp. Tệp nào ở đâu: [structure.md](structure.md).

| Lớp | Tệp |
|---|---|
| `SessionController` | `lib/modules/session/controller.dart` |
| `ReadinessCheck, Connection, Listening, FrameSender` | `lib/modules/session/` |
| `RequestTurn, ResponsePlayer, Clarification` | `lib/modules/request/` |
| `SafetyAlerts, SafetyQuestion` | `lib/modules/safety/` |
| `SpeechQueue` | `lib/modules/voice/queue.dart` |
| `HttpWebSocketNetwork` | `lib/modules/network/client.dart` |
| `ConnectionLifecycle` | `hina/modules/session/service.py` |
| `FrameIntake, MessageRouter, Outbox` | `hina/modules/session/ (frames, messages, view)` |
| `AudioIntake, SessionRequests, RequestWorker` | `hina/modules/request/ (controller, queue, worker)` |
| `RequestPipeline, FeatureRouter, VoiceCommands` | `hina/modules/request/ (service, router, commands)` |
| `SpeechInput, SpeechOutput` | `hina/modules/speech/ (asr, tts)` |
| `IntentStep` | `hina/modules/intent/service.py` |
| `ReadText, FindObject, DescribeScene, GeneralChat` | `hina/modules/{reading,objects,scene,chat}/service.py` |
| `SafetyMonitor, HazardTracker` | `hina/modules/safety/ (service, model)` |
| `AsrApi, TtsApi, NluApi, OcrApi, VlmApi, ...` | `api.py trong module tương ứng` |

## 1. Mở App và mở phiên

```mermaid
sequenceDiagram
    actor U as Người dùng
    participant SC as SessionController
    participant RC as ReadinessCheck
    participant C as Connection
    participant N as HttpWebSocketNetwork
    participant L as ConnectionLifecycle
    U->>SC: Mở App
    SC->>RC: start()
    RC->>N: checkReadiness()
    N-->>RC: ready (chưa nói gì về cảnh báo)
    RC-->>U: "Hina đã sẵn sàng"
    U->>SC: Chạm hoặc bấm
    SC->>C: open()
    C->>N: connect()
    N->>L: tạo phiên, mở WebSocket
    C->>N: activate(ảnh, mẫu âm thanh)
    N->>L: SESSION_READY
    L->>L: kiểm tra ảnh, âm thanh, bộ cảnh báo
    L-->>N: SESSION_ACTIVE (safety_available)
    N-->>C: trạng thái phiên
    C-->>U: "Hina sẵn sàng. Cảnh báo đang bật."
```

## 2. Đường đi chung của một yêu cầu

Năm chức năng đều đi qua đường này, chỉ khác bước "chức năng".

```mermaid
sequenceDiagram
    actor U as Người dùng
    participant Li as Listening
    participant T as RequestTurn
    participant AI as AudioIntake
    participant W as RequestWorker
    participant P as RequestPipeline
    participant SI as SpeechInput
    participant IS as IntentStep
    participant F as FeatureRouter
    participant SO as SpeechOutput
    participant O as Outbox
    participant R as ResponsePlayer
    U->>Li: Bấm, rồi nói
    Li->>T: send(âm thanh) khi im 1,5 giây hoặc bấm Gửi
    T->>AI: ảnh, rồi âm thanh
    AI->>W: qua SessionRequests (mỗi lúc một yêu cầu)
    W->>P: handle(âm thanh, ảnh)
    P->>SI: transcribe() qua Deepgram
    SI-->>P: văn bản
    P->>IS: parse() qua DeepSeek
    IS-->>P: ý định, đối tượng
    P->>F: execute(ý định, ảnh)
    F-->>P: câu trả lời
    P->>SO: reply() lấy giọng đọc
    SO-->>P: chữ và âm thanh
    W->>O: send_reply()
    O->>R: kết quả
    R-->>U: đọc câu trả lời
    R->>O: RESPONSE_COMPLETED
```

## 3. Đọc chữ, đọc chữ trên đồ vật

```mermaid
sequenceDiagram
    participant F as FeatureRouter
    participant RT as ReadText
    participant D as TargetDetectionApi
    participant O as OcrApi
    F->>RT: read(ảnh, đồ vật hoặc không)
    opt Người dùng nêu đồ vật
        RT->>D: tìm đồ vật
        D-->>RT: khung bao
        RT->>RT: không thấy hoặc thấy nhiều thì trả lời ngay, không đọc
        RT->>RT: cắt ảnh theo khung
    end
    RT->>O: read(ảnh)
    O-->>RT: các đoạn chữ
    RT-->>F: nội dung đọc được
```

Kết quả đọc chữ dùng giọng điện thoại để khỏi chờ tổng hợp giọng.

## 4. Tìm đồ vật, liệt kê đồ vật

```mermaid
sequenceDiagram
    participant F as FeatureRouter
    participant FO as FindObject
    participant T as TargetDetectionApi
    participant D as DetectionApi
    F->>FO: run(ý định, ảnh)
    alt Có tên đồ vật
        FO->>T: tìm theo tên (SAM3)
        T-->>FO: khung bao
    else Hỏi chung
        FO->>D: phát hiện (coco/40)
        D-->>FO: khung bao
    end
    FO->>FO: bỏ khung tin cậy thấp và khung trùng
    FO-->>F: "Hina phát hiện ... ở bên trái"
```

## 5. Mô tả cảnh, hỏi chi tiết

```mermaid
sequenceDiagram
    participant F as FeatureRouter
    participant S as DescribeScene
    participant V as VlmApi
    F->>S: run(ý định, ảnh)
    S->>V: analyze(ảnh, câu hỏi)
    V-->>S: nội dung, trạng thái đối tượng
    alt Có nhiều đối tượng giống nhau
        S-->>F: hỏi người dùng muốn cái nào
    else
        S-->>F: câu trả lời
    end
```

## 6. Hỏi ngoài ảnh

```mermaid
sequenceDiagram
    participant F as FeatureRouter
    participant G as GeneralChat
    participant Q as GeneralQaApi
    F->>G: run(câu hỏi)
    G->>Q: answer(câu hỏi)
    Q-->>G: câu trả lời
    G-->>F: câu trả lời
```

## 7. Cảnh báo nguy hiểm

Chạy song song, không đi qua hàng đợi yêu cầu.

```mermaid
sequenceDiagram
    participant FS as FrameSender
    participant FI as FrameIntake
    participant M as SafetyMonitor
    participant D as DetectionApi
    participant H as HazardTracker
    participant A as SafetyAlerts
    participant Q as SpeechQueue
    loop Liên tục khi cảnh báo bật
        FS->>FI: ảnh
        FI->>M: submit(ảnh, thời điểm chụp)
        M->>M: bỏ ảnh cũ, ảnh quá tối, thu còn 640 px
        M->>D: detect()
        D-->>M: vật thể
        M->>H: update(vật thể)
        H-->>M: cảnh báo cần phát
    end
    M->>A: alert
    A->>Q: chen ngang câu đang đọc
    A->>M: SAFETY_ACK
```

Trang `/debug` hiện khung hình đang phân tích, từng vật và lý do cảnh báo hay không.

## 8. Máy chủ hỏi lại

```mermaid
sequenceDiagram
    participant P as RequestPipeline
    participant C as Clarification
    participant Li as Listening
    participant T as RequestTurn
    P->>C: câu hỏi lại
    C->>C: tắt micro, đọc câu hỏi, mở micro
    C->>Li: chờ trả lời (8 giây)
    Li->>T: câu trả lời kèm mã câu hỏi
    T->>P: resolve với yêu cầu gốc
    Note over C: Hết hạn thì gửi CLARIFICATION_TIMEOUT
```

## 9. Kết thúc phiên

```mermaid
sequenceDiagram
    actor U as Người dùng
    participant SC as SessionController
    participant C as Connection
    participant P as RequestPipeline
    participant V as VoiceCommands
    alt Bấm Kết thúc, giữ màn hình 5 giây, hoặc thoát App
        U->>SC: requestEndSession()
        SC->>C: stop()
    else Nói "Hina kết thúc"
        P->>V: match(văn bản)
        V-->>P: kết thúc
        P-->>C: kết quả END_SESSION
    end
    C->>C: dừng ảnh, micro, camera, đóng phiên
    C-->>U: "Đã kết thúc phiên hỗ trợ"
```

## 10. Bật, tắt cảnh báo trong Cài đặt

```mermaid
sequenceDiagram
    actor U as Người dùng
    participant A as SafetyAlerts
    participant F as FrameSender
    participant R as MessageRouter
    participant L as ConnectionLifecycle
    U->>A: gạt công tắc
    opt Bật lại
        A->>F: gửi một ảnh mới trước
    end
    A->>R: SAFETY_ENABLED
    R->>L: set_safety()
```
