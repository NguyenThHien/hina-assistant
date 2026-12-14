import asyncio
from types import SimpleNamespace

from hina.core.limits import ProcessingLimits
from hina.modules.request.model import Reply
from hina.modules.request.queue import SessionRequests


# Dựng hàng đợi thật, chỉ thay phần xử lý AI và đường gửi.
def make_queue(process):
    events, results = [], []

    async def send(event):
        events.append(event)

    async def send_reply(entry):
        results.append(entry.request_id)

    queue = SessionRequests("session", ProcessingLimits(_env_file=None), process, send, send_reply)
    return queue, events, results


# Đang xử lý thì từ chối yêu cầu thứ hai; trả kết quả xong mới nhận tiếp.
def test_second_request_is_refused_until_the_first_one_is_answered():
    async def run():
        gate, started = asyncio.Event(), []

        async def process(entry, action):
            started.append(entry.request_id)
            await gate.wait()
            return Reply("GENERAL_QA", str(entry.request_id), b"")

        queue, events, results = make_queue(process)
        try:
            await queue.submit(1, b"one")
            await asyncio.sleep(0)
            await queue.submit(2, b"two")
            assert events[-1]["code"] == "REQUEST_BUSY" and events[-1]["request_id"] == 2
            assert started == [1]

            gate.set()
            await asyncio.sleep(0)
            assert results == [1]
            # App đang đọc câu 1 mà người dùng chạm để hỏi câu mới.
            await queue.submit(3, b"three")
            await asyncio.sleep(0)
            assert started == [1, 3] and results == [1, 3]
            assert queue.requests[1].state == "COMPLETED"
        finally:
            await queue.close()

    asyncio.run(run())


# Gửi lại cùng audio không chạy hai lần; hủy thì mở khóa ngay.
def test_duplicate_audio_is_idempotent_and_cancel_releases_the_lock():
    async def run():
        started = []

        async def process(entry, action):
            started.append(entry.request_id)
            await asyncio.Event().wait()

        queue, events, results = make_queue(process)
        try:
            await queue.submit(1, b"one")
            await asyncio.sleep(0)
            await queue.submit(1, b"one")
            assert events[-1]["type"] == "REQUEST_STATE"
            await queue.submit(1, b"different")
            assert events[-1]["code"] == "REQUEST_ID_CONFLICT"
            await queue.cancel(1)
            await queue.submit(2, b"two")
            await asyncio.sleep(0)
            assert started == [1, 2] and results == []
        finally:
            await queue.close()

    asyncio.run(run())


# Câu "cái đó" lấy đối tượng của yêu cầu ngay trước.
def test_reference_to_the_previous_object_uses_the_previous_result():
    async def run():
        contexts = []

        async def process(entry, action):
            if entry.request_id == 1:
                nlu = SimpleNamespace(intents=[SimpleNamespace(target_obj="chai màu đỏ")])
                return Reply("OBJECT_QUERY", "Đã tìm thấy", b"", nlu_result=nlu)
            contexts.append(await queue.previous_target(entry, "Đọc chữ trên cái đó"))
            return Reply("READ_TEXT", "Nội dung chữ", b"")

        queue, _, _ = make_queue(process)
        try:
            await queue.submit(1, b"one")
            await asyncio.sleep(0)
            await queue.submit(2, b"two")
            await asyncio.sleep(0)
            assert contexts == ["Đối tượng của yêu cầu trước: chai màu đỏ"]
        finally:
            await queue.close()

    asyncio.run(run())
