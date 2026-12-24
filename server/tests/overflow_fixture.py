"""Disposable loopback service for the OVER_QUOTA integration test."""

import os
import signal
from datetime import UTC, datetime, timedelta

import uvicorn

from yangyang.identity import capacity
from yangyang.main import create_app

from .conftest import isolated_database


def main():
    if os.getenv("YY_ENV") != "test":
        raise RuntimeError("仅限本地 test 环境")
    # Uvicorn replays SIGTERM after shutdown. Unwind the schema context on replay.
    signal.signal(signal.SIGTERM, signal.default_int_handler)
    with isolated_database() as db:
        app = create_app(engine=db)
        start = datetime(2026, 10, 24, 5, tzinfo=UTC)
        now = start
        capacity.clock = lambda: now

        @app.post("/fixture/{day}")
        def jump(day: int):
            nonlocal now
            now = start + timedelta(days=day)
            return {}

        uvicorn.run(app, host="127.0.0.1", port=18765)


if __name__ == "__main__":
    main()
