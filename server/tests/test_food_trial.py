import base64
import io
from hashlib import sha256
from uuid import uuid4

import pytest
from PIL import Image
from sqlalchemy import text

from .test_care_grants import GRANTS, answer, bootstrap, items, request_for
from .test_child_registration import CREATE, form
from .test_feeding import READ, WRITE, feed, target
from .test_parent_invitations import home, post
from .test_stop_care import stop


@pytest.mark.parametrize("expired", [True, False])
def test_trial_scope_and_photo(client, engine, expired):
    owner, partner, gran = bootstrap(client, engine, 6571 if expired else 6581)
    key = target(items(client, owner, "/v1/managed-children")[0])
    post(
        client,
        owner,
        CREATE,
        form(client, engine, owner, home(client, owner)) | {"nickname": "暖暖"},
    )
    (sibling,) = [
        target(x) for x in items(client, owner, "/v1/managed-children") if target(x) != key
    ]
    grant = post(client, owner, GRANTS, request_for(client, owner, gran, category="food"))
    answer(client, gran, grant)
    scope = {"target": grant["grantId"]}

    def space(user):
        h = items(client, user, "/v1/spaces")[0]
        return {"family": h["familyId"], "member": h["member"]}

    table = io.BytesIO()
    Image.new("RGB", (8, 8), "orange").save(table, "JPEG")
    raw = table.getvalue()
    dst = space(partner)
    post(
        client,
        owner,
        "/v1/photos/change",
        space(owner)
        | {
            "recipient": dst["member"],
            "target": post(client, partner, "/v1/photos/list", dst)["here"],
            "asset": str(uuid4()),
            "version": 0,
            "access": "original",
            "data": base64.b64encode(raw).decode(),
            "digest": sha256(raw).hexdigest(),
        },
    )
    assert not post(client, gran, READ, scope)["items"]
    body = feed(grant["grantId"], "克") | {
        "amount": 26,
        "note": "〔辅食尝试 v1〕辅食 · 南瓜粥\n食材 · 南瓜、大米\n观察 · 先闻了闻",
    }
    saved = post(client, gran, WRITE, body)
    assert post(client, gran, WRITE, body) == saved
    assert saved["items"][0]["note"] == body["note"]
    assert not post(client, owner, READ, {"target": sibling})["items"]
    post(client, partner, READ, scope, 404)
    pending = body | {"requestId": str(uuid4())}
    assert post(client, gran, WRITE, pending)["conflict"]
    if expired:
        with engine.begin() as conn:
            conn.execute(
                text(
                    "UPDATE care_grants SET starts_at=now()-interval '2 hours', ends_at=now() WHERE grant_id=:id"
                ),
                {"id": grant["grantId"]},
            )
    else:
        stop(client, owner, grant)
    post(client, gran, READ, scope, 409)
    post(client, gran, WRITE, pending, 409)
    assert len(post(client, owner, READ, {"target": key})["items"]) == 1
