from __future__ import annotations

from typing import Protocol

from parsers.twitter_models import TwitterResult


class TwitterProviderFailure(RuntimeError):
    def __init__(
        self,
        code: str,
        message: str,
        *,
        provider: str,
        retryable: bool = False,
        status_code: int | None = None,
        detail: str = "",
    ):
        super().__init__(message)
        self.code = code
        self.provider = provider
        self.retryable = retryable
        self.status_code = status_code
        self.detail = detail


class TwitterProvider(Protocol):
    name: str

    def parse(
        self,
        post_id: str,
        canonical_url: str = "",
        trace_id: str = "unknown",
    ) -> TwitterResult:
        ...

