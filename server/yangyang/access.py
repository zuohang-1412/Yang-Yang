"""S04. Only isolated tests supply evidence. No client or deployment switch."""

CORE = ("identity", "originals", "withdrawal", "export", "restore")
COMMUNITY = ("visitors", "minors", "review", "reports", "complaints", "staffing", "appeals")


def evidence() -> dict[str, bool]:
    # No verified operational sign-off yet. Do not infer it from feature counts.
    return {}


def stage() -> int:
    checks = evidence()
    if not checks or not all(checks.get(key) is True for key in CORE):
        return 0
    return 2 if all(checks.get(key) is True for key in COMMUNITY) else 1
