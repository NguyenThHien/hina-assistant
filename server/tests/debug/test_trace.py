import asyncio
import io
import time
from types import SimpleNamespace
from unittest.mock import AsyncMock

from PIL import Image

from hina.core.limits import ProcessingLimits
from hina.modules.debug.model import MAX_MEDIA, DebugLog
from hina.modules.intent.model import NluIntent
from hina.modules.objects.api import Detection
from hina.modules.reading.api import OcrRegion, OcrResult
from hina.modules.request.router import FeatureRouter
from hina.modules.safety.model import HazardTracker
from hina.modules.safety.service import SafetyMonitor
from hina.shared.pool import ModulePool
from hina.shared.steps import StepRunner


def limits(**values):
    return ProcessingLimits(_env_file=None, **values)


def jpeg():
    data = io.BytesIO()
    Image.new("RGB", (100, 100), (120, 120, 120)).save(data, format="JPEG")
    return data.getvalue()


def intent(name, target=None, scope="FULL_IMAGE"):
    return NluIntent(
        intent=name,
        intent_confidence=0.9,
        scope=scope,
        target_obj=target,
        target_confidence=0.9 if target else None,
        target_status="IDENTIFIED" if target else "NO_TARGET",
        query="câu hỏi",
    )


def collect():
    notes = []
    return notes, lambda stage, **data: notes.append({"stage": stage} | data)


def router(ai):
    bounds = limits()
    pool = ModulePool(bounds)
    return FeatureRouter(ai, StepRunner(bounds, pool), pool, bounds)


def test_tracker_explains_every_detection():
    tracker = HazardTracker(limits(safety_min_confidence=0.6, safety_warning_area=0.12))
    near = Detection("chair", (0.25, 0.2, 0.75, 0.6), 0.9)
    tracker.update(
        [
            near,
            Detection("laptop", (0.2, 0.2, 0.8, 0.8), 0.9),
            Detection("person", (0.0, 0.0, 0.5, 0.5), 0.4),
            Detection("bottle", (0.0, 0.0, 0.1, 0.1), 0.9),
            Detection("car", (0.0, 0.0, 0.1, 0.1), 0.9),
        ],
        1,
        100,
    )
    why = {row["label"]: row["decision"] for row in tracker.report}

    assert "không nằm trong danh sách vật cản" in why["laptop"]
    assert "0.40 thấp hơn 0.60" in why["person"]
    assert "cần từ 12%" in why["car"]
    assert "chờ thêm khung" in why["chair"]
    tracker.update([near], 1.1, 100.1)
    assert tracker.report[0]["decision"].startswith("Cảnh báo")
    tracker.update([near], 1.2, 100.2)
    assert "Đã cảnh báo" in tracker.report[0]["decision"]


def monitored_frame(detect, **values):
    notes, note = collect()

    async def run():
        monitor = SafetyMonitor(
            SimpleNamespace(detect=detect),
            AsyncMock(),
            limits=limits(safety_enabled=True, **values),
            note=note,
        )
        worker = asyncio.create_task(monitor.run())
        monitor.submit(jpeg(), time.time())
        await asyncio.sleep(0.3)
        worker.cancel()
        await asyncio.gather(worker, return_exceptions=True)
        await monitor.close()

    asyncio.run(run())
    return [item for item in notes if item["stage"] == "safety"]


def test_safety_frame_reports_image_and_detections():
    found = AsyncMock(return_value=[Detection("laptop", (0.1, 0.1, 0.9, 0.9), 0.9)])
    [note] = monitored_frame(found)

    assert note["status"] == "completed"
    assert note["image"] == jpeg()
    assert note["detections"][0]["label"] == "laptop"
    assert note["messages"] == []


def test_safety_detector_failure_is_not_silent():
    [note] = monitored_frame(AsyncMock(side_effect=RuntimeError("quota exceeded")))

    assert note["status"] == "failed"
    assert "quota exceeded" in note["reason"]


def test_quiet_safety_frames_do_not_flood_the_event_list():
    log = DebugLog(True)
    log.add("s", None, "connect")
    for _ in range(3):
        log.add("s", None, "safety", status="completed", detections=[], messages=[], image=b"jpg")
    log.add("s", None, "safety", status="completed", detections=[], messages=[{"type": "alert"}])

    stages = [event["stage"] for event in log.events()]
    assert stages.count("safety") == 2
    assert log.sessions()["s"]["safety"]["status"] == "completed"
    assert log.safety_frame("s") == b"jpg"
    log.forget("s")
    assert log.safety_frame("s") is None


def test_each_request_keeps_its_own_image_and_audio():
    log = DebugLog(True)
    log.add("s", None, "connect")
    for rid in range(1, MAX_MEDIA + 2):
        log.audio("s", rid, b"\x00\x00" * 1600)
        log.add("s", rid, "vision:start", image=f"image-{rid}".encode())

    assert log.latest_frame("s", 2) == b"image-2"
    assert log.latest_audio("s", 2).startswith(b"RIFF")
    assert log.latest_frame("s", 1) is None
    assert log.sessions()["s"]["media"][str(MAX_MEDIA)] == {"image": True, "audio": True}
    assert log.events()[-1]["image"] == {"bytes": len(f"image-{MAX_MEDIA + 1}")}


def test_heartbeats_are_not_recorded():
    log = DebugLog(True)
    log.add("s", None, "send:pong")
    assert log.events() == []


def test_feature_failure_is_traced_with_its_cause():
    notes, note = collect()
    ai = SimpleNamespace(vlm=SimpleNamespace(analyze=AsyncMock(side_effect=RuntimeError("HTTP 402"))))

    asyncio.run(router(ai).execute(intent("DESCRIBE_SCENE", scope="SCENE"), jpeg(), note))

    [route] = [item for item in notes if item["stage"] == "route"]
    assert route["status"] == "failed"
    assert "HTTP 402" in route["message"]


def test_object_search_traces_input_and_rejected_boxes():
    notes, note = collect()
    weak = Detection("bottle", (0.1, 0.1, 0.5, 0.5), 0.2)
    ai = SimpleNamespace(target_finder=SimpleNamespace(detect=AsyncMock(return_value=[weak])))

    asyncio.run(router(ai).execute(intent("OBJECT_QUERY", "chai nước", "OBJECT"), jpeg(), note))

    start = next(item for item in notes if item["stage"] == "objects:start")
    assert start["input"] == {"target": "chai nước", "image": {"bytes": len(jpeg())}}
    [filtered] = [item for item in notes if item["stage"] == "filter"]
    assert "0.20 thấp hơn" in filtered["output"][0]["decision"]


def test_reading_text_traces_ocr_input_and_output():
    notes, note = collect()
    region = OcrRegion(text="Sữa", confidence=0.9, order=0, box=(0.1, 0.1, 0.5, 0.2), break_after="SPACE")
    ai = SimpleNamespace(
        ocr=SimpleNamespace(read=AsyncMock(return_value=OcrResult(regions=[region]))), target_finder=None
    )

    asyncio.run(router(ai).execute(intent("READ_TEXT"), jpeg(), note))

    done = next(item for item in notes if item["stage"] == "ocr")
    assert done["status"] == "completed"
    assert done["output"].regions[0].text == "Sữa"
