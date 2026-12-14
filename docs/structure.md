# Cấu trúc mã nguồn

Server và App chia theo module chức năng. Trong module, tên tệp cho biết vai trò:

| Tên tệp | Vai trò (MVC) |
|---|---|
| `controller` | **C**: nhận dữ liệu vào và điều phối |
| `service` | Xử lý nghiệp vụ |
| `model` | **M**: dữ liệu và trạng thái |
| `view` | **V**: thứ trả ra cho App hoặc người dùng |
| `api` | Gọi dịch vụ AI bên ngoài |

## Server: `server/src/hina`

```text
main.py                 khởi động
core/                   cấu hình và ghép nối (settings, limits, services, container, errors)
shared/                 dùng chung: ảnh, âm thanh, chữ, HTTP; steps + pool (giới hạn thời gian, hàng đợi)
modules/
  session/              kết nối với App
    routes.py             HTTP: tạo, xem, xóa phiên
    controller.py         WebSocket
    messages.py           thông điệp JSON từ App
    connection.py         một kết nối: ghép các phần của phiên
    service.py            kích hoạt phiên, bật/tắt cảnh báo
    model.py              phiên và kho phiên
    view.py               gửi kết quả về App
    frames.py             nhận ảnh
    frame_cache.py        giữ ảnh mới nhất
    protocol.py, auth.py  khung dữ liệu, token
  request/              một yêu cầu từ đầu đến cuối
    controller.py         nhận âm thanh
    queue.py, worker.py   mỗi lúc một yêu cầu
    service.py            giọng nói -> ý định -> chức năng -> giọng trả lời
    router.py             chọn chức năng
    dialogue.py           hỏi lại khi chưa rõ
    commands.py           câu "Hina kết thúc", xác nhận
    model.py              câu trả lời, lỗi báo cho người dùng
  speech/               asr (giọng -> chữ), tts (chữ -> giọng)
  intent/               hiểu yêu cầu
  reading/              đọc chữ
  objects/              tìm và liệt kê đồ vật
  scene/                mô tả cảnh, hỏi chi tiết
  chat/                 hỏi ngoài ảnh
  safety/               cảnh báo: service (quét), model (quyết định), toggle (hỏi bật)
  debug/                trang /debug: controller, model, view.html
```

`server/tests` chia thư mục theo đúng tên các module.

## App: `mobile/lib`

```text
main.dart               ghép thiết bị thật
app/                    app, config, routes, theme, prefs, policy
modules/
  intro/                màn giới thiệu
  permission/           màn cấp quyền (view) và quyền (service)
  home/                 trang chủ: view, nút nói, vùng chạm
  camera/               màn camera: view, service, model, preview
  settings/             cài đặt
  session/              phiên hỗ trợ
    controller.dart       cửa vào của giao diện
    context.dart          trạng thái dùng chung
    readiness, connection, listening, frames
    state, timing, messages
  request/              service (gửi), response (đọc trả lời), clarification, pending, deadline
  safety/               alerts (đọc cảnh báo), question (hỏi bật)
  voice/                capture, vad, detector, activation, playback, queue, clips
  network/              client, manager, events, protocol, connectivity, failure
shared/                 widgets dùng chung, kiểm tra thiết bị
```

`mobile/test` chia thư mục theo đúng tên các module.

## Trạng thái của App

| Trạng thái | Chạm màn hình | Tự chuyển |
|---|---|---|
| Sẵn sàng (`ready`) | Bắt đầu nghe | |
| Đang nghe (`listening`) | Gửi | Im 1,5 giây sau khi nói: gửi. Không nói gì 6 giây: nhắc một lần rồi về Sẵn sàng |
| Đang xử lý (`processing`) | Đọc "đang xử lý yêu cầu trước" | Có kết quả, lỗi hoặc quá hạn |
| Đang đọc (`speaking`) | Ngắt đọc, nghe câu mới | Đọc xong: Sẵn sàng |

App chỉ nghe sau khi bấm hoặc chạm (`wakeByVoice: false` trong `main.dart`), để Hina không tự kích hoạt.

Trình tự từng chức năng: [sequences.md](sequences.md).
