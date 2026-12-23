def credentials(n):
    return {"phone": f"1390000{n:04d}", "password": f"fictional-test-{n}", "device": "ios"}


def bearer(session):
    return {"Authorization": "Bearer " + session["token"]}


def sample_video():
    """Use the same ten-frame synthetic clip as the mobile integration tests."""
    import base64
    from pathlib import Path

    sample = (
        Path(__file__).resolve().parents[2] / "mobile/integration_test/backup_sample.dart"
    ).read_text()
    raw = sample.split("base64Decode(", 1)[1].split("'", 2)[1]
    return base64.b64decode(raw, validate=True) + b"\x00\x04\x00\x00free" + bytes(262136)
