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
