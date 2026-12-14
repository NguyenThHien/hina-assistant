import 'dart:typed_data';

import 'package:hina_mobile/modules/network/events.dart';

typedef SessionValidationInputs = ({
  Uint8List image,
  Uint8List audio,
  DateTime capturedAt
});

abstract class NetworkManager {
  Stream<ServerEvent> get events;
  bool get isConnected;
  String? get sessionId;
  Future<Map<String, dynamic>> checkReadiness({bool safetyEnabled = true});
  void configureSession({required bool safetyEnabled});
  void updateConnectivity(bool online);
  Future<void> connect();
  Future<void> activate(Uint8List image, Uint8List audio,
      {DateTime? capturedAt,
      Future<SessionValidationInputs> Function()? refreshInputs});
  Future<Map<String, dynamic>> sessionStatus();
  void sendAudio(int requestId, Uint8List pcm);
  void sendImage(int frameId, Uint8List jpeg, {DateTime? capturedAt});
  void sendControl(Map<String, Object> message);
  Future<void> endSession();
  Future<void> close();
}
