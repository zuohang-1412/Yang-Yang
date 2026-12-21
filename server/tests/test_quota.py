from sqlalchemy.orm import Session

from yangyang.identity.models import Account, Person
from yangyang.identity.quota import personal_grants


def test_only_active_accounts_receive_personal_space(engine):
    with Session(engine) as db:
        a, b = Account(public_id="YY0000000086"), Account(public_id="YY0000000087")
        db.add_all([a, b])
        db.flush()
        adult = Person(nickname="禾", account_id=a.account_id)
        peer = Person(nickname="禾", account_id=b.account_id)
        child = Person(nickname="禾")
        db.add_all([adult, peer, child])
        db.flush()
        assert not personal_grants(db, {child.person_id})
        first = personal_grants(db, {adult.person_id, child.person_id})
        second = personal_grants(db, {adult.person_id, peer.person_id})
        assert first == {a.account_id: 5}
        assert first | second == {a.account_id: 5, b.account_id: 5}
        b.active = False
        assert personal_grants(db, {peer.person_id}) == {}


def test_quota_cannot_target_another_account(client):
    from .support import bearer
    from .test_invitations import register

    url = "/v1/me/quota"
    assert client.get(url).status_code == 401
    a, b = register(client, 8681), register(client, 8682)
    for user, other in [(a, b), (b, a)]:
        result = client.get(
            url, headers=bearer(user), params={"owner": other["profile"]["yangyangId"]}
        )
        assert result.json() == {"owner": user["profile"]["yangyangId"], "freeGb": 5}
