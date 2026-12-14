import 'package:flutter/material.dart';

class HinaHeading extends StatelessWidget {
  /// Nhận tiêu đề trang và lời gợi ý tùy chọn.
  const HinaHeading(this.title, {super.key, this.hint});

  final String title;
  final String? hint;

  /// Dựng tiêu đề ngữ nghĩa và lời gợi ý của trang.
  @override
  Widget build(BuildContext context) {
    final hint = this.hint;
    return Column(children: [
      Semantics(
        header: true,
        child: Text(title,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 26, height: 1.43)),
      ),
      if (hint != null) ...[
        const SizedBox(height: 13),
        Text(hint,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 13.6, height: 1.76)),
      ],
    ]);
  }
}
