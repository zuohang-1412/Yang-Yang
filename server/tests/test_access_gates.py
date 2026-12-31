import pytest

from yangyang import access

CORE = ("identity", "originals", "withdrawal", "export", "restore")
PUBLIC = ("visitors", "minors", "review", "reports", "complaints", "staffing", "appeals")
READY = dict.fromkeys(CORE + PUBLIC, True)


@pytest.mark.parametrize("key", CORE + PUBLIC)
@pytest.mark.parametrize("value", [None, False, 1, "yes"])
def test_every_condition_is_required(monkeypatch, key, value):
    evidence = READY.copy()
    monkeypatch.setattr(access, "evidence", lambda: evidence)
    assert access.stage() == 2
    evidence[key] = value
    assert access.stage() == (0 if key in CORE else 1)
    del evidence[key]
    assert access.stage() == (0 if key in CORE else 1)


def test_closed_by_default(monkeypatch):
    monkeypatch.setenv("YY_MODERATION_DRILL", "1")
    assert access.stage() == 0
    monkeypatch.setattr(access, "evidence", lambda: dict.fromkeys(CORE, True))
    assert access.stage() == 1
