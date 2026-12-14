/// Trạng thái hiển thị của App.
enum SessionState {
  init,
  needsPermission,
  permissionBlocked,
  ready,
  listening,
  processing,
  speaking,
  disconnected,
  error,
  ended,
}

/// Vòng đời phiên hỗ trợ với máy chủ.
enum SupportSessionPhase { idle, starting, active, reconnecting, ending }
