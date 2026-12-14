import 'dart:async';

/// Giữ deadline riêng từng yêu cầu, không để timer cũ hủy nhầm yêu cầu mới.
class PendingRequests {
  /// Tách hạn chờ tiếp nhận và hạn chờ toàn bộ xử lý.
  PendingRequests(
      {required this.requestTimeout,
      required this.receiptTimeout,
      required this.onTimeout,
      required this.onReceiptTimeout});
  Duration requestTimeout;
  Duration receiptTimeout;
  final void Function(int) onTimeout;
  final void Function(int) onReceiptTimeout;
  final _requests = <int, Timer>{};
  final _receipts = <int, Timer>{};
  final _parents = <int, int>{};

  /// Một audio làm rõ có mã riêng, nhưng phản hồi cuối vẫn thuộc yêu cầu gốc.
  int root(int wireId) => _parents[wireId] ?? wireId;

  /// Chỉ nhận sự kiện cho yêu cầu còn hiệu lực.
  bool contains(int id) => _requests.containsKey(root(id));

  /// Lấy yêu cầu cuối đang chờ để giao diện tiếp tục theo dõi sau phản hồi trước.
  int? get latest => _requests.isEmpty ? null : _requests.keys.last;

  /// Tạo hoặc đặt lại hạn chờ của đúng yêu cầu đang được bổ sung thông tin.
  void start(int id) {
    _requests.remove(id)?.cancel();
    _requests[id] = Timer(requestTimeout, () => onTimeout(id));
  }

  /// Tạm dừng deadline xử lý trong khi người dùng nghe câu hỏi xác nhận.
  void suspend(int id) => _requests[id]?.cancel();

  /// Chờ ACK cho từng gói audio, kể cả audio xác nhận hoặc làm rõ.
  void sent(int wireId, int rootId) {
    _parents[wireId] = rootId;
    _receipts.remove(wireId)?.cancel();
    _receipts[wireId] = Timer(receiptTimeout, () => onReceiptTimeout(rootId));
  }

  /// ACK của audio cũ không tác động đến timer audio mới.
  void acknowledge(int wireId) => _receipts.remove(wireId)?.cancel();

  /// Câu hỏi hoặc kết quả từ server cũng chứng minh audio của yêu cầu đã được nhận.
  void accepted(int rootId) {
    for (final entry in _parents.entries.where((e) => e.value == rootId)) {
      _receipts.remove(entry.key)?.cancel();
    }
  }

  /// Thu hồi toàn bộ timer và audio con của đúng yêu cầu đã hoàn thành hoặc hủy.
  void remove(int id) {
    final parent = root(id);
    _requests.remove(parent)?.cancel();
    final children = _parents.entries
        .where((e) => e.value == parent)
        .map((e) => e.key)
        .toList();
    for (final child in children) {
      _receipts.remove(child)?.cancel();
      _parents.remove(child);
    }
  }

  /// Phiên đóng phải dọn cả những yêu cầu không còn được hiển thị trên giao diện.
  void clear() {
    for (final timer in [..._requests.values, ..._receipts.values]) {
      timer.cancel();
    }
    _requests.clear();
    _receipts.clear();
    _parents.clear();
  }
}
