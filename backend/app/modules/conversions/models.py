import enum
import uuid
from datetime import datetime

from sqlalchemy import BigInteger, ForeignKey, Index, String
from sqlalchemy.orm import Mapped, mapped_column

from app.core.db import Base, IdMixin, TimestampMixin, str_enum


class ConversionStatus(enum.StrEnum):
    AWAITING_UPLOAD = "awaiting_upload"
    QUEUED = "queued"
    CONVERTING = "converting"
    DONE = "done"
    FAILED = "failed"


class Conversion(Base, IdMixin, TimestampMixin):
    """An Office file turned into a PDF on the server. Lives a day or so, then is purged."""

    __tablename__ = "conversions"
    __table_args__ = (
        Index(
            "ix_conversions_organization_id_user_id_status", "organization_id", "user_id", "status"
        ),
        Index("ix_conversions_expires_at", "expires_at"),
    )

    organization_id: Mapped[uuid.UUID] = mapped_column(
        ForeignKey("organizations.id", ondelete="CASCADE")
    )
    user_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"))
    file_name: Mapped[str] = mapped_column(String(255))
    mime_type: Mapped[str] = mapped_column(String(127))
    size_bytes: Mapped[int] = mapped_column(BigInteger)
    status: Mapped[ConversionStatus] = mapped_column(str_enum(ConversionStatus))
    error_code: Mapped[str | None] = mapped_column(String(100))
    input_key: Mapped[str] = mapped_column(String(500))
    output_key: Mapped[str | None] = mapped_column(String(500))
    output_size_bytes: Mapped[int | None] = mapped_column(BigInteger)
    started_at: Mapped[datetime | None]
    expires_at: Mapped[datetime]
