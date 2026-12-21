"""Personal grants are derived, never issued by a family membership."""

from uuid import UUID

from sqlalchemy import select
from sqlalchemy.orm import Session

from .models import Account, Person


def personal_grants(db: Session, people: set[UUID]) -> dict[UUID, int]:
    """Internal accounting in GB. Never expose the roster to a client."""
    owners = (
        select(Account.account_id).join(Person).where(Person.person_id.in_(people), Account.active)
    )
    return dict.fromkeys(db.scalars(owners), 5)
