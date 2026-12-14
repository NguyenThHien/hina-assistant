# Câu "có/không" bật cảnh báo chỉ qua ASR, không đưa vào NLU hay hàng đợi yêu cầu.
import asyncio

from hina.shared.confirm import match_confirmation

_AFFIRMATIVE = {"co", "dong y", "bat", "bat canh bao"}
_NEGATIVE = {"khong", "khong dong y", "khong bat"}


class SafetyChoice:
    def __init__(self, connection) -> None:
        self.connection = connection
        self._tasks: set[asyncio.Task] = set()

    def start(self, payload: bytes, rid: int):
        task = asyncio.create_task(self._decide(payload, rid))
        self._tasks.add(task)
        task.add_done_callback(self._tasks.discard)

    async def _decide(self, payload, rid):
        connection = self.connection
        pipeline = connection.c.pipeline
        choice = "UNKNOWN"
        try:
            audio = await pipeline.speech_input.prepare(payload)
            text = await pipeline.transcribe_confirmation(audio)
            confirmed = match_confirmation(text, _AFFIRMATIVE, _NEGATIVE)
            if confirmed is not None:
                choice = "YES" if confirmed else "NO"
                await connection.lifecycle.set_safety(confirmed)
        except Exception:
            # Không coi lỗi ASR hoặc dữ liệu sai là đồng ý bật chức năng.
            pass
        if connection.lifecycle.current():
            status = connection.lifecycle.status("SAFETY_CHOICE_RESULT")
            await connection.out.json(status | {"request_id": rid, "choice": choice})

    async def close(self):
        tasks = list(self._tasks)
        for task in tasks:
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
