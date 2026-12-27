"""Annual selections reference live sources and never store their content."""

from uuid import UUID

from sqlalchemy.orm import Mapped, mapped_column

from yangyang.database import Base


class Selection(Base):
    __tablename__ = "annual_selections"
    kind: Mapped[str] = mapped_column(primary_key=True)
    key: Mapped[UUID] = mapped_column(primary_key=True)
    child: Mapped[UUID]
    parent: Mapped[UUID]
    revision: Mapped[int]
    state: Mapped[str]

    def reset(self):
        self.state = "available"
        self.revision += 1
