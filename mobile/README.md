# Hina mobile — Flutter Android

Hướng dẫn đầy đủ, dùng đường dẫn `D:\Hina`, nằm ở [README chính](../README.md#chạy-trên-windows-và-điện-thoại-thật): chuẩn bị server/model → kiểm tra health → cài app qua USB → thao tác trên app. Màn theo dõi input/output và lỗi từng giai đoạn được hướng dẫn tại [Theo dõi luồng trên máy server](../README.md#theo-dõi-luồng-trên-máy-server).

### Chạy nhanh qua USB khi server đã sẵn sàng

```powershell
Set-Location D:\Hina\mobile
$adb = "$env:LOCALAPPDATA\Android\Sdk\platform-tools\adb.exe"
& $adb devices -l
& $adb -s DY8HXC7XOZU4LZZ5 reverse tcp:8000 tcp:8000
& "C:\dev\flutter\bin\flutter.bat" pub get
& "C:\dev\flutter\bin\flutter.bat" run -d DY8HXC7XOZU4LZZ5 --dart-define=HINA_SERVER=http://127.0.0.1:8000
```

Thay mã thiết bị nếu dùng điện thoại khác. Giữ cáp khi chạy bản USB; sau khi cắm lại, chạy lại `reverse`. Mở [màn debug](http://127.0.0.1:8000/debug) trên laptop, rồi bấm **Bắt đầu trò chuyện** trên app, nói yêu cầu và bấm **Dừng và gửi**. Khi bắt đầu bằng giọng nói, app tự gửi sau khoảng 1 giây im lặng sau tiếng nói. Cả hai chế độ đều giới hạn bản thu 10 giây.

## Cấu hình và kiểm thử

Client thu âm/ảnh và phát phản hồi; model chạy ở server. Cấu hình công khai tại `.env` theo [.env.example](.env.example):

```powershell
Copy-Item .env.example .env # Chỉ khi chưa có file riêng
flutter pub get
flutter run --dart-define-from-file=.env
flutter analyze
flutter test
flutter build apk --debug --dart-define-from-file=.env
```

`HINA_SERVER=http://10.0.2.2:8000` cho emulator. Thiết bị thật cần địa chỉ server truy cập được; bản phát hành dùng HTTPS/WSS. API key và JWT secret không được đặt trong `.env` mobile vì giá trị sẽ có trong APK.

## Test qua Wi-Fi, không cần USB

Máy tính và điện thoại cùng Wi-Fi. Giữ gateway và các dịch vụ model chạy trên máy tính. Gateway cần lắng nghe mạng LAN:

```powershell
Set-Location D:\Hina\server
& "D:\Hina\server\.venv\Scripts\python.exe" -m uvicorn hina.main:app --host 0.0.0.0 --port 8000
```

Chỉ chạy lệnh trên khi chưa có gateway chiếm cổng 8000. Model vẫn dùng địa chỉ `127.0.0.1` trên máy tính.

Đặt `HINA_SERVER=http://<IPv4 Wi-Fi của máy tính>:8000` trong `mobile/.env`; thêm IP đó vào cấu hình HTTP của bản debug tại `android/app/src/debug/res/xml/network_security_config.xml`, rồi build lại APK. Cài file `build/app/outputs/flutter-apk/app-debug.apk` trực tiếp trên điện thoại; không cần USB khi sử dụng. Nếu IP máy tính thay đổi, cần cập nhật cấu hình và build lại.

Trên điện thoại, mở `http://<IPv4 Wi-Fi của máy tính>:8000/health`: phải hiện `{"status":"ok"}`. Nếu Windows chặn, mở PowerShell **Run as administrator** và tạo quy tắc chỉ cho mạng con Wi-Fi (thay IP theo máy):

```powershell
New-NetFirewallRule -Name "Hina-LAN-Test-8000" -DisplayName "Hina LAN test TCP 8000" -Direction Inbound -Action Allow -Protocol TCP -LocalPort 8000 -LocalAddress 172.16.100.37 -RemoteAddress LocalSubnet -InterfaceAlias "Wi-Fi" -Profile Any
```

Wi-Fi khách có thể chặn các thiết bị kết nối với nhau; khi đó dùng mạng riêng cho cả hai thiết bị. Đây là bản test HTTP trong mạng LAN; triển khai qua Internet cần HTTPS/WSS.

## Điều khiển

- Lúc chờ: VAD nghe trong foreground, chưa mở camera/kết nối server. Nói hoặc bấm Bắt đầu để thu ngay và mở phiên.
- Mỗi lượt: đệm tối đa 1 giây trước tiếng nói, tổng bản thu tối đa 10 giây. Khi kích hoạt bằng giọng nói, tự gửi sau 1 giây im lặng kể từ khi có tiếng nói. Khi bắt đầu bằng nút, giữ thu đến khi bấm Dừng và gửi hoặc đủ giới hạn; không tự gửi chỉ vì người dùng ngừng nói. Không tạo đệm giả khi vừa mở micro.
- Trong phiên: camera gửi JPEG định kỳ cho Safety. Khi ngừng nói, gửi audio để ASR/NLU định tuyến; nếu đang mở mạng thì giữ audio chờ ảnh đầu tiên rồi mới gửi.
- Kết thúc: yêu cầu qua lời nói hoặc nút; xác nhận/tiếp tục qua giọng nói hoặc nút trên màn trò chuyện.
- Xác nhận kết thúc, app xuống nền hoặc mất kết nối: dừng tác vụ phiên. Khi foreground và có quyền, VAD vẫn có thể khởi động phiên mới; không tự nối lại một phiên đã dừng.
- Nguy hiểm ngắt lời và lặp tối đa ba lần cho một sự kiện; warning đọc một lần, ưu tiên trước kết quả. Kết quả chờ theo thứ tự; server không có audio thì dùng TTS điện thoại.
- Camera/micro lỗi hoặc quét vật cản gián đoạn có thông báo; phản hồi cũ sau timeout/kết thúc bị bỏ qua.

Trạng thái chờ và xử lý được đọc khi bật hướng dẫn giọng nói; chỉ báo đang xử lý sau khi micro đã dừng lượt thu. Không đọc hướng dẫn ghi âm vào chính câu đang thu. Kết quả, lỗi và cảnh báo vẫn được đọc khi tắt hướng dẫn. Thông báo xử lý còn chờ sẽ được bỏ khi kết quả đã đến.

VAD theo năng lượng (`HINA_VAD_THRESHOLD_DB`), chưa nhận riêng từ khóa. App bị buộc dừng không thể nghe “Hina ơi”; phải mở lại app. Giới hạn tiếng ồn, TalkBack, tiếng vọng, độ trễ camera/micro và quyền hệ thống cần kiểm tra trên máy thật.

## Cấu trúc

`session/`: vòng đời phiên và lượt; `voice/`: VAD/đệm/im lặng; `network/`: HTTPS/WSS, heartbeat, điều khiển; `camera/`: ảnh; `audio/`: phát tiếng và hàng đợi ưu tiên; `ui/`: giao diện; `prefs/`: tùy chọn; `permissions/`: quyền thiết bị; `config.dart`: cấu hình build công khai.
