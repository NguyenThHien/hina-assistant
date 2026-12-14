import 'package:flutter/material.dart';
import 'package:hina_mobile/app/app.dart';
import 'package:hina_mobile/app/config.dart';
import 'package:hina_mobile/app/prefs.dart';
import 'package:hina_mobile/modules/camera/service.dart';
import 'package:hina_mobile/modules/network/client.dart';
import 'package:hina_mobile/modules/network/connectivity.dart';
import 'package:hina_mobile/modules/permission/service.dart';
import 'package:hina_mobile/modules/session/controller.dart';
import 'package:hina_mobile/modules/voice/playback.dart';
import 'package:hina_mobile/modules/voice/vad.dart';

/// Nạp tùy chọn và ghép các thành phần của ứng dụng.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await AppPrefs.load();
  // Chỉ nghe khi người dùng bấm nút; tiếng động xung quanh không mở lượt thu.
  final mic = MicVad(thresholdDb: AppConfig.vadThresholdDb, wakeByVoice: false);
  runApp(
    HinaApp(
      prefs: prefs,
      controller: SessionController(
        connectivity: const AndroidDeviceConnectivity(),
        network: HttpWsNetworkManager(serverUrl),
        camera: DeviceCameraManager(),
        capture: mic.capture,
        playback: TtsAudioPlayback(),
        permissions: DevicePermissions(),
        voice: mic,
        requestTimeout:
            const Duration(seconds: AppConfig.requestTimeoutSeconds),
      ),
    ),
  );
}
