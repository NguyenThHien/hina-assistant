import itertools
from dataclasses import dataclass

from hina.core.limits import ProcessingLimits
from hina.modules.objects.api import Detection
from hina.modules.objects.labels import vietnamese_name
from hina.shared.geometry import area, direction
from hina.shared.validation import intersection_over_union, valid_box, valid_confidence


@dataclass
class HazardTrack:
    track_id: str
    detection: Detection
    consecutive: int = 1
    absent_since: float | None = None
    risk_level: str = "LOW"
    image_displacement: tuple[float, float] = (0, 0)
    image_area_growth: float = 0


class HazardTracker:
    # Theo dõi bằng nhãn và IoU; không xem diện tích ảnh là khoảng cách theo mét.
    def __init__(self, limits: ProcessingLimits):
        self.limits = limits
        self.tracks: dict[str, HazardTrack] = {}
        # (nhãn, vị trí) -> (mức, thời điểm) đã đọc; không theo track vì camera rung tạo track mới.
        self._announced: dict[tuple[str, str], tuple[str, float]] = {}
        self._ids = itertools.count(1)
        self._alerts = itertools.count(1)
        self._last_frame = None
        self.report: list[dict] = []  # quyết định cho từng vật ở khung gần nhất, cho trang gỡ lỗi

    # Vị trí chỉ là ba vùng trên ảnh, không phải hướng né tránh an toàn.
    def position(self, box):
        return direction(box, self.limits.direction_left_boundary, self.limits.direction_right_boundary)

    # Mức cao chỉ thể hiện vật cản lớn trên vùng nhìn chính giữa, không suy ra va chạm.
    def risk(self, detection):
        size = area(detection.box)
        if size >= self.limits.safety_high_area and self.position(detection.box) == "ahead":
            return "HIGH"
        return "MEDIUM" if size >= self.limits.safety_warning_area else "LOW"

    # Giữ track qua mất dấu ngắn và chỉ xóa sau chuỗi khung hợp lệ liên tục.
    def update(self, detections, now: float, wall_time: float) -> list[dict]:
        continuous = (
            self._last_frame is not None and now - self._last_frame <= self.limits.safety_frame_max_age_s
        )
        self._last_frame = now
        self.report = []
        matched = set()
        ready = []
        messages = []
        unique = []
        for detection in sorted(
            detections,
            key=lambda item: item.confidence if valid_confidence(item.confidence) else -1,
            reverse=True,
        ):
            reason = self._rejection(detection, unique)
            if reason:
                self._explain(detection, reason)
                continue
            unique.append(detection)
        for detection in unique:
            candidates = [
                track
                for track in self.tracks.values()
                if track.track_id not in matched
                and track.detection.label == detection.label
                and intersection_over_union(track.detection.box, detection.box)
                >= self.limits.safety_track_iou
            ]
            track = (
                max(candidates, key=lambda item: intersection_over_union(item.detection.box, detection.box))
                if candidates
                else None
            )
            if track is None:
                track = HazardTrack(str(next(self._ids)), detection)
                self.tracks[track.track_id] = track
                previous_risk, previous_position = "LOW", self.position(detection.box)
            else:
                previous_risk = track.risk_level
                previous_position = self.position(track.detection.box)
                previous = track.detection.box
                current = detection.box
                track.image_displacement = (
                    (current[0] + current[2] - previous[0] - previous[2]) / 2,
                    (current[1] + current[3] - previous[1] - previous[3]) / 2,
                )
                previous_area = area(previous)
                track.image_area_growth = (
                    area(current) / previous_area - 1 if continuous and previous_area else 0
                )
                track.consecutive = track.consecutive + 1 if continuous and track.absent_since is None else 1
                track.detection, track.absent_since = detection, None
            matched.add(track.track_id)
            track.risk_level = self.risk(detection)
            if (
                track.risk_level == "MEDIUM"
                and self.position(detection.box) == "ahead"
                and track.consecutive >= self.limits.safety_medium_confirm_frames
                and track.image_area_growth >= self.limits.safety_approach_growth
            ):
                track.risk_level = "HIGH"
            if previous_risk in {"HIGH", "MEDIUM"} and (
                previous_risk != track.risk_level or previous_position != self.position(detection.box)
            ):
                messages.append({"type": "alert_clear", "track_id": track.track_id})
            if track.risk_level == "LOW":
                size = area(detection.box) if valid_box(detection.box) else 0
                self._explain(
                    detection,
                    f"Không cảnh báo: chiếm {size:.0%} ảnh, cần từ {self.limits.safety_warning_area:.0%}",
                )
                continue
            needed = self.limits.safety_medium_confirm_frames
            if track.risk_level == "MEDIUM" and track.consecutive < needed:
                self._explain(detection, f"Chưa cảnh báo: chờ thêm khung ({track.consecutive}/{needed})")
                continue
            position = self.position(detection.box)
            wait = self._silence_left(detection.label, position, track.risk_level, now)
            if wait > 0:
                self._explain(detection, f"Đã cảnh báo, nhắc lại sau {wait:.1f} s nếu còn")
                continue
            self._announced[detection.label.casefold(), position] = track.risk_level, now
            ready.append(track)
            self._explain(detection, f"Cảnh báo mức {track.risk_level}")
        for track in list(self.tracks.values()):
            if track.track_id in matched:
                continue
            track.consecutive = 0
            if track.absent_since is None or not continuous:
                track.absent_since = now
            if now - track.absent_since >= self.limits.safety_lost_track_s:
                messages.append({"type": "alert_clear", "track_id": track.track_id})
                del self.tracks[track.track_id]
        high = [track for track in ready if track.risk_level == "HIGH"]
        if high:
            messages.append(self._alert(high, wall_time))
        for track in ready:
            if track.risk_level == "MEDIUM":
                messages.append(self._alert([track], wall_time))
        return messages

    # Số giây còn phải im lặng; mức tăng từ MEDIUM lên HIGH được đọc ngay.
    def _silence_left(self, label: str, position: str, level: str, now: float) -> float:
        said = self._announced.get((label.casefold(), position))
        if said is None or (level == "HIGH" and said[0] != "HIGH"):
            return 0
        repeat = self.limits.safety_high_repeat_s if level == "HIGH" else self.limits.safety_medium_repeat_s
        return repeat - (now - said[1])

    def _rejection(self, detection, accepted) -> str | None:
        if detection.label.casefold() not in self.limits.safety_hazard_labels:
            return f"Bỏ qua: '{detection.label}' không nằm trong danh sách vật cản"
        if not valid_box(detection.box):
            return "Bỏ qua: khung bao không hợp lệ"
        if not valid_confidence(detection.confidence):
            return "Bỏ qua: độ tin cậy không hợp lệ"
        minimum = self.limits.safety_min_confidence
        if detection.confidence < minimum:
            return f"Bỏ qua: độ tin cậy {detection.confidence:.2f} thấp hơn {minimum:.2f}"
        if any(
            other.label == detection.label
            and intersection_over_union(other.box, detection.box) >= self.limits.duplicate_iou_threshold
            for other in accepted
        ):
            return "Bỏ qua: trùng với khung khác"
        return None

    def _explain(self, detection, decision: str) -> None:
        boxed = valid_box(detection.box)
        self.report.append(
            {
                "label": detection.label,
                "name": vietnamese_name(detection.label),
                "confidence": detection.confidence,
                "box": list(detection.box) if boxed else None,
                "area": area(detection.box) if boxed else None,
                "position": self.position(detection.box) if boxed else None,
                "decision": decision,
            }
        )

    # Không khẳng định chuyển động hay độ an toàn khi chưa có dữ liệu chuyên biệt xác minh.
    def _alert(self, tracks, wall_time):
        track = tracks[0]
        position = self.position(track.detection.box)
        direction = {"left": "bên trái", "right": "bên phải", "ahead": "phía trước"}[position]
        high = track.risk_level == "HIGH"
        names = list(dict.fromkeys(vietnamese_name(item.detection.label) for item in tracks))
        text = (
            f"Cảnh báo, phía trước có {', '.join(names)}. Hãy dừng lại."
            if len(tracks) > 1
            else f"{'Cảnh báo' if high else 'Chú ý'}, có {names[0]} ở {direction}."
        )
        return {
            "type": "alert",
            "alert_id": str(next(self._alerts)),
            "track_id": track.track_id,
            "track_ids": [item.track_id for item in tracks],
            "hazard_type": track.detection.label,
            "risk_level": track.risk_level,
            "position": position,
            "alert_text": text,
            "timestamp": wall_time,
            "expires_at": wall_time + self.limits.safety_alert_ttl_s,
            "image_displacement": track.image_displacement,
            "image_area_growth": track.image_area_growth,
        }

    # Hủy các cảnh báo còn giữ khi camera ngắt hoặc người dùng tắt chức năng.
    def reset(self):
        cleared = [{"type": "alert_clear", "track_id": track_id} for track_id in self.tracks]
        self.tracks.clear()
        self._announced.clear()
        self._last_frame = None
        return cleared
