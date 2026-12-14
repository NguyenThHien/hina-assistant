import 'package:hina_mobile/app/policy.dart';

/// Các thời gian chờ: giá trị mặc định của App, máy chủ ghi đè qua `client_policy`.
class SessionTiming {
  SessionTiming({
    required Duration maxListen,
    required Duration requestTimeout,
    required Duration audioReceiptTimeout,
    required Duration ttsFallbackTimeout,
    required Duration clarificationResponseTimeout,
    required Duration frameInterval,
    required Duration alertCooldown,
    required Duration dangerRepeatGap,
    required this.safetyStatusSettle,
    required this.stillWorkingAfter,
  })  : _maxListen = maxListen,
        _requestTimeout = requestTimeout,
        _audioReceiptTimeout = audioReceiptTimeout,
        _ttsFallbackTimeout = ttsFallbackTimeout,
        _clarificationResponseTimeout = clarificationResponseTimeout,
        _frameInterval = frameInterval,
        _alertCooldown = alertCooldown,
        _dangerRepeatGap = dangerRepeatGap;

  final policy = RuntimePolicy();
  final Duration _maxListen;
  final Duration _requestTimeout;
  final Duration _audioReceiptTimeout;
  final Duration _ttsFallbackTimeout;
  final Duration _clarificationResponseTimeout;
  final Duration _frameInterval;
  final Duration _alertCooldown;
  final Duration _dangerRepeatGap;
  final Duration safetyStatusSettle;
  final Duration stillWorkingAfter;

  Duration get maxListen => policy.duration('max_audio_seconds', _maxListen);
  Duration get requestTimeout =>
      policy.duration('request_timeout_s', _requestTimeout);
  Duration get audioReceiptTimeout =>
      policy.duration('audio_receipt_timeout_s', _audioReceiptTimeout);
  Duration get ttsFallbackTimeout =>
      policy.duration('tts_fallback_wait_timeout_s', _ttsFallbackTimeout);
  Duration get clarificationResponseTimeout =>
      policy.duration('clarification_timeout_s', _clarificationResponseTimeout);
  Duration get frameInterval =>
      policy.duration('capture_interval_s', _frameInterval);
  Duration get alertCooldown =>
      policy.duration('safety_medium_repeat_s', _alertCooldown);
  Duration get dangerRepeatGap =>
      policy.duration('safety_high_repeat_s', _dangerRepeatGap);
  int get deviceAttempts => policy.number('device_retry_attempts', 2).toInt();
  Duration get deviceTimeout =>
      policy.duration('device_retry_timeout_s', const Duration(seconds: 3));
}
