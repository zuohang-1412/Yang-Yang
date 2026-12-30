def test_public_index(client, caplog):
    response = client.get("/v1/knowledge")
    assert response.headers["cache-control"] == "no-store"
    assert response.json()["edition"] == "US-20261226-1"
    path = "/v1/knowledge/report"
    body = {"edition": response.json()["edition"], "reason": "链接失效"}
    assert client.post(path, json=body).status_code == 204
    assert "链接失效" in caplog.text
    for extra in [{"owner": "虚构"}, {"reason": "私人手记"}, {"edition": "未知"}]:
        assert client.post(path, json=body | extra).status_code >= 400
    assert "私人手记" not in caplog.text


def test_parenting(client, caplog, monkeypatch):
    path = "/v1/knowledge/parenting"
    index = client.get(path).json()
    assert "幼儿" in index["stages"]
    report = {"edition": index["edition"], "stage": "幼儿", "reason": "时长存疑"}
    assert client.post(path, json=report).status_code == 204
    assert "CDC-20240515-1 幼儿 时长存疑" in caplog.text
    for extra in [{"query": "隐私"}, {"stage": "隐私"}, {"edition": "旧版"}, {"reason": "隐私"}]:
        assert client.post(path, json=report | extra).status_code >= 400
    monkeypatch.setenv("YY_WITHDRAW_PARENTING", "幼儿")
    assert "幼儿" not in client.get(path).json()["stages"]
    assert "隐私" not in caplog.text
