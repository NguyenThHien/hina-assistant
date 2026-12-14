# Câu lệnh về phiên được xử lý ngay, không cần gọi NLU.
from hina.modules.request.model import Reply
from hina.modules.speech.tts import SpeechOutput
from hina.shared.confirm import match_confirmation
from hina.shared.steps import Note, noop
from hina.shared.text import normalize_words

END_PROMPT = "Bạn muốn kết thúc phiên phải không? Nói đồng ý hoặc tiếp tục, hoặc dùng nút xác nhận."
GOODBYE = "Đã kết thúc phiên. Tạm biệt bạn."
_END = {"ket thuc", "ket thuc phien", "dung phien", "tam biet hina"}
# Gọi đủ tên Hina là đủ rõ để đóng phiên ngay, không hỏi lại.
_END_NOW = {"hina ket thuc", "hina ket thuc phien"}
_YES = frozenset({"dong y", "xac nhan", "co", "dung roi", "ket thuc", "dung phien"})
_NO = frozenset({"khong", "khong dong y", "tiep tuc", "huy", "khong ket thuc"})


class VoiceCommands:
    def __init__(self, speech: SpeechOutput) -> None:
        self._speech = speech

    # Trả None khi câu nói là một yêu cầu bình thường.
    async def match(self, text: str, note: Note = noop) -> Reply | None:
        words = normalize_words(text)
        if words in _END_NOW:
            return await self._speech.reply("END_SESSION", GOODBYE, note=note, end_session=True)
        if words in _END:
            return await self._speech.reply("END_SESSION", END_PROMPT, note=note, confirmation_required=True)
        return None

    # Đang hỏi "kết thúc phiên?": chỉ chấp nhận câu đồng ý hoặc từ chối rõ ràng.
    async def confirm(self, text: str, note: Note = noop) -> Reply:
        words = normalize_words(text)
        note("confirmation", input=text, output=words, status="completed")
        confirmed = match_confirmation(words, _YES, _NO)
        if confirmed is True:
            return await self._speech.reply("END_SESSION", GOODBYE, note=note, end_session=True)
        if confirmed is False:
            return await self._speech.reply("CONTINUE_SESSION", "Mình tiếp tục hỗ trợ bạn.", note=note)
        return await self._speech.reply("END_SESSION", END_PROMPT, note=note, confirmation_required=True)
