from dataclasses import dataclass

from hina.core.contracts import AiServices
from hina.core.settings import Settings
from hina.modules.debug.model import DebugLog
from hina.modules.request.service import RequestPipeline
from hina.modules.session.model import InMemoryStore


@dataclass(frozen=True)
class Container:
    settings: Settings
    store: InMemoryStore
    ai: AiServices
    pipeline: RequestPipeline
    debug: DebugLog
