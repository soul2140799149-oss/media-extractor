from __future__ import annotations

import logging
import time

from parsers.twitter_models import TwitterResult
from services.twitter_provider_base import TwitterProvider, TwitterProviderFailure


class TwitterProviderChain:
    def __init__(self, providers: list[TwitterProvider]):
        self.providers = providers
        self.logger = logging.getLogger(__name__)

    def parse(
        self,
        post_id: str,
        canonical_url: str = "",
        trace_id: str = "unknown",
    ) -> TwitterResult:
        failures: list[TwitterProviderFailure] = []
        no_video_results: list[TwitterResult] = []
        for provider in self.providers:
            started = time.monotonic()
            try:
                result = provider.parse(post_id, canonical_url, trace_id)
                if not result.videos:
                    no_video_results.append(result)
                    continue
                return result
            except TwitterProviderFailure as exc:
                failures.append(exc)
                self.logger.warning(
                    "Twitter provider failed trace_id=%s provider=%s code=%s status=%s elapsed_ms=%s",
                    trace_id,
                    exc.provider,
                    exc.code,
                    exc.status_code if exc.status_code is not None else "none",
                    int((time.monotonic() - started) * 1000),
                )

        if no_video_results:
            raise TwitterProviderFailure(
                "TWITTER_NO_VIDEO",
                "该 X/Twitter 帖子中没有找到公开视频。",
                provider=no_video_results[0].provider,
            )
        raise TwitterProviderFailure(
            "TWITTER_ALL_PROVIDERS_FAILED",
            f"三个解析方式都没有找到视频。错误编号：{trace_id}",
            provider="provider_chain",
            retryable=any(item.retryable for item in failures),
            detail=" | ".join(f"{item.provider}:{item.code}" for item in failures),
        )
