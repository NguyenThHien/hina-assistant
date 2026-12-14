import 'package:flutter/material.dart';
import 'package:hina_mobile/modules/camera/service.dart';

/// Camera lớn, giữ đúng tỷ lệ ảnh và dùng chung trên màn xem/ghi âm.
class CameraPreviewPanel extends StatelessWidget {
  const CameraPreviewPanel({super.key, required this.camera, this.height});
  final CameraManager camera;
  final double? height;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
        child: ClipRRect(
          borderRadius: BorderRadius.circular(20),
          child: Container(
            height: height ??
                (MediaQuery.sizeOf(context).height * .4).clamp(320.0, 400.0),
            color: const Color(0xFFF5E7ED),
            child: Stack(fit: StackFit.expand, children: [
              Center(child: camera.preview()),
              Center(
                  child: FractionallySizedBox(
                widthFactor: .58,
                heightFactor: .45,
                child: DecoratedBox(
                    decoration: BoxDecoration(
                  border: Border.all(color: Colors.white, width: 2),
                  borderRadius: BorderRadius.circular(12),
                )),
              )),
            ]),
          ),
        ),
      );
}
