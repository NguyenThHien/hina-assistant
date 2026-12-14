# Hina mobile

Flutter Android. Server gọi các API AI; xem [hướng dẫn API](../docs/api-setup.md).

Cấu trúc thư mục `lib`: [docs/structure.md](../docs/structure.md).

Nút **Kiểm tra lại** dùng khi camera, micro hoặc máy chủ chưa sẵn sàng.

## USB

Chạy Server trước. Bật gỡ lỗi USB, cắm điện thoại, mở khóa và cho phép kết nối. Các lệnh dưới đây dùng khi chỉ có một thiết bị; cần `flutter` trong PATH.

```powershell
Set-Location D:\Hina-Assistant\mobile
$adb = "$env:LOCALAPPDATA\Android\Sdk\platform-tools\adb.exe"
& $adb devices -l
& $adb reverse tcp:8000 tcp:8000
flutter pub get
flutter run --dart-define=HINA_SERVER=http://127.0.0.1:8000
```

Cấp quyền camera/micro. Giữ cáp khi dùng bản USB; chạy lại `reverse` sau khi cắm lại.

## Wi-Fi

1. Cho máy tính và điện thoại vào mạng có thể truy cập lẫn nhau. Gateway phải chạy với `--host 0.0.0.0`.
2. Mở `http://<IP máy tính>:8000/health` trên điện thoại; phải trả `{"status":"ok"}`. Nếu không mở được, kiểm tra firewall và tính năng cô lập thiết bị của Wi-Fi.
3. Sao chép `.env.example` thành `.env` nếu chưa có. Đặt `HINA_SERVER=http://<IP máy tính>:8000`.
4. Thêm IP máy tính vào [cấu hình HTTP debug](android/app/src/debug/res/xml/network_security_config.xml), theo mẫu có sẵn.
5. Build và cài APK:

```powershell
Set-Location D:\Hina-Assistant\mobile
flutter pub get
flutter build apk --debug --dart-define-from-file=.env
```

APK ở `D:\Hina-Assistant\mobile\build\app\outputs\flutter-apk\app-debug.apk`. Chuyển file sang điện thoại và cài; sau đó không cần USB. Máy tính vẫn phải chạy Server. Đổi IP thì cập nhật cấu hình và build lại. Cần kiểm tra truy cập trên mạng Wi-Fi thực tế của bạn.

## Sử dụng

Bấm **Bắt đầu** hoặc chạm màn hình → nói yêu cầu → ngừng nói 1,5 giây (hoặc chạm) thì Hina tự gửi → đợi trả lời → chạm để hỏi tiếp. Nút **Kết thúc**, giữ màn hình 5 giây hoặc nói "Hina kết thúc" để dừng phiên.

Tiếng bíp đi lên là bắt đầu ghi, đi xuống là đã gửi. Mỗi câu tối đa 10 giây; không nói gì trong 6 giây thì Hina hỏi lại. App chỉ nghe sau khi bạn bấm hoặc chạm.

## Cấu hình và kiểm tra

`mobile/.env` chỉ chứa cấu hình công khai; không đặt API key hoặc JWT secret trong app. Emulator dùng `http://10.0.2.2:8000`; bản triển khai Internet cần HTTPS/WSS.

```powershell
Set-Location D:\Hina-Assistant\mobile
flutter analyze
flutter test
```
