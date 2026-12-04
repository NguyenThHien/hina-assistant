from dataclasses import dataclass

from hina.ai.base import AiServices
from hina.config import Settings
from hina.debug import DebugLog
from hina.orchestrator.router import Orchestrator
from hina.session.store import InMemoryStore


@dataclass(frozen=True)
class Container:
    settings: Settings
    store: InMemoryStore
    ai: AiServices
    orchestrator: Orchestrator
    debug: DebugLog
