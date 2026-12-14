import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:hina_mobile/modules/camera/service.dart';
import 'package:hina_mobile/modules/network/events.dart';
import 'package:hina_mobile/modules/network/manager.dart';
import 'package:hina_mobile/modules/permission/service.dart';
import 'package:hina_mobile/modules/voice/capture.dart';
import 'package:hina_mobile/modules/voice/playback.dart';

class FakeNetwork implements NetworkManager {
  final _controller = StreamController<ServerEvent>.broadcast();
  final sent = <String>[];
  final controls = <Map<String, Object>>[];
  final clientStates = <Map<String, Object>>[];
  bool connected = false;
  int connects = 0;
  bool endSessionCalled = false;

  @override
  Stream<ServerEvent> get events => _controller.stream;
  @override
  bool get isConnected => connected;
  @override
  String? get sessionId => 'test-session';
  @override
  Future<Map<String, dynamic>> checkReadiness(
          {bool safetyEnabled = true}) async =>
      {'ready': true, 'accepting_sessions': true, 'safety_available': true};
  @override
  void configureSession({required bool safetyEnabled}) {}
  @override
  void updateConnectivity(bool online) {}
  @override
  Future<void> activate(Uint8List image, Uint8List audio,
      {DateTime? capturedAt,
      Future<SessionValidationInputs> Function()? refreshInputs}) async {}
  @override
  Future<Map<String, dynamic>> sessionStatus() async =>
      {'state': 'ACTIVE', 'safety_enabled': true, 'safety_available': true};
  @override
  Future<void> connect() async => connects++;
  @override
  void sendAudio(int requestId, Uint8List pcm) => sent.add('audio:$requestId');
  @override
  void sendImage(int frameId, Uint8List jpeg, {DateTime? capturedAt}) =>
      sent.add('image:$frameId');
  @override
  void sendControl(Map<String, Object> message) {
    if (message['type'] == 'client_state') {
      clientStates.add(message);
    } else {
      controls.add(message);
      sent.add('control:$message');
    }
  }

  @override
  Future<void> endSession() async {
    endSessionCalled = true;
    connected = false;
  }

  @override
  Future<void> close() async {}

  void emit(ServerEvent event) {
    if (event is ConnectedEvent) connected = true;
    if (event is DisconnectedEvent) connected = false;
    _controller.add(event);
  }
}

class FakeCamera implements CameraManager {
  int starts = 0;
  int stops = 0;
  @override
  Future<void> start() async {
    starts++;
  }

  @override
  Future<Uint8List?> capture() async => Uint8List.fromList([9]);
  @override
  Widget preview() => const SizedBox.shrink();
  @override
  Future<void> stop() async {
    stops++;
  }
}

class FakeCapture implements AudioCapture {
  @override
  Future<Uint8List> validationSample({int minimumBytes = 320}) async =>
      Uint8List(minimumBytes);
  int starts = 0;
  int stops = 0;
  Exception? stopError;
  @override
  bool get heardSpeech => true;
  @override
  Future<void> start({bool fromVoice = false}) async {
    starts++;
  }

  @override
  Future<Uint8List> stop() async {
    stops++;
    final error = stopError;
    stopError = null;
    if (error != null) throw error;
    return Uint8List.fromList([1, 2, 3]);
  }
}

class FakePlayback implements AudioPlayback, SpeechFailurePlayback {
  final spoken = <String>[];
  final played = <int>[];
  Object? playError;
  Object? speakError;
  int failureClips = 0;

  @override
  Future<void> playSpeechFailure() async {
    failureClips++;
  }

  Completer<void>? speechGate;

  @override
  Future<void> play(Uint8List mp3) async {
    played.add(mp3.length);
    if (playError case final e?) throw e;
  }

  @override
  Future<void> speak(String text) async {
    spoken.add(text);
    if (speakError case final error?) throw error;
    final gate = speechGate;
    speechGate = null;
    await gate?.future;
  }

  @override
  Future<void> stop() async {}
}

class FakePermissions implements Permissions {
  FakePermissions(this.onCheck, this.onRequest);
  PermissionResult onCheck;
  PermissionResult onRequest;
  int settingsOpened = 0;

  @override
  Future<PermissionResult> check() async => onCheck;
  @override
  Future<PermissionResult> request() async => onCheck = onRequest;
  @override
  Future<PermissionResult> statusOf(AppPermission p) async => onCheck;
  @override
  Future<PermissionResult> requestOf(AppPermission p) async => onRequest;
  @override
  Future<void> openSettings() async => settingsOpened++;
}
