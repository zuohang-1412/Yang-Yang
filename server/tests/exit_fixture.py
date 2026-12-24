"""Disposable loopback fixture. Transfer only synthetic test packages."""

import os
import signal

import uvicorn
from sqlalchemy import select
from sqlalchemy.orm import Session

from yangyang.family.models import Family, Membership
from yangyang.identity.models import Account, CloudSample, Person
from yangyang.main import create_app

from .conftest import isolated_database


def main():
    if os.getenv("YY_ENV") != "test":
        raise RuntimeError("test only")
    signal.signal(signal.SIGTERM, signal.default_int_handler)
    with isolated_database() as db:
        app = create_app(engine=db)
        packages = {}

        @app.post("/fixture/packages/{name}")
        def package(name: str, data: dict):
            if data:
                packages[name] = data
            return packages[name]

        @app.post("/fixture/seed/{owner}/{other}")
        def seed(owner: str, other: str):
            with Session(db) as session:

                def person(key):
                    return session.scalar(
                        select(Person).join(Account).where(Account.public_id == key)
                    )

                a, b = person(owner), person(other)
                f = Family()
                session.add(f)
                session.flush()
                viewer = Membership(
                    family_id=f.family_id, person_id=a.person_id, manages_roster=True
                )
                session.add(viewer)
                session.flush()
                ref = str(viewer.member_ref)
                session.add(
                    Membership(
                        family_id=f.family_id,
                        person_id=b.person_id,
                        sample={
                            ref: ["export"],
                            "title": "授权故事",
                            "home": {ref: ["view", "download"], "title": "不可迁出"},
                        },
                    )
                )
                for p, text in ((a, "本人隔离资料"), (b, "他人私人文件")):
                    session.add(
                        CloudSample(
                            owner=p.account_id,
                            sample=1,
                            content=text,
                            size_bytes=len(text.encode()),
                            held=True,
                        )
                    )
                session.commit()
            return {}

        uvicorn.run(app, host="127.0.0.1", port=18765)


if __name__ == "__main__":
    main()
