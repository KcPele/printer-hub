"""Office files converted to PDF on the server. The worker does the converting."""

import tempfile
import uuid
from datetime import UTC, datetime, timedelta
from pathlib import Path

import structlog
from sqlalchemy import delete, func, select
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker

from app.adapters.storage import get_object_storage
from app.core import idempotency, tasks
from app.core.config import get_settings
from app.core.db import session_scope
from app.core.errors import (
    ConflictError,
    NotFoundError,
    PermissionDeniedError,
    ValidationFailedError,
)
from app.modules.conversions.converter import ConversionFailed, Converter, soffice_convert
from app.modules.conversions.models import Conversion, ConversionStatus
from app.modules.conversions.schemas import CONVERTIBLE_TYPES, ConversionCreate
from app.modules.documents import service as documents
from app.modules.documents.schemas import UploadInstructions
from app.modules.feature_flags import service as feature_flags
from app.modules.organizations.context import OrgContext
from app.modules.organizations.schemas import OrganizationSettings

log = structlog.get_logger(__name__)

CONVERT_TASK = "convert_document"
UNSTARTED_LIFETIME = timedelta(days=1)
FINISHED_LIFETIME = timedelta(hours=1)
# Longer than the worker task's own limit, so only a conversion whose task died is caught.
STUCK_AFTER = timedelta(minutes=40)
_ACTIVE = (ConversionStatus.QUEUED, ConversionStatus.CONVERTING)


def allowed(flags: dict[str, bool], settings: OrganizationSettings) -> bool:
    """Whether this organization can convert: the files go through server storage."""
    return (
        flags.get("office_convert", False)
        and flags.get("cloud_documents", False)
        and settings.document_storage_mode != "local_only"
    )


def input_key(organization_id: uuid.UUID, conversion_id: uuid.UUID) -> str:
    return f"organizations/{organization_id}/conversions/{conversion_id}/in"


def output_key(organization_id: uuid.UUID, conversion_id: uuid.UUID) -> str:
    return f"organizations/{organization_id}/conversions/{conversion_id}/out.pdf"


async def get(session: AsyncSession, ctx: OrgContext, conversion_id: uuid.UUID) -> Conversion:
    # A conversion is its requester's alone; anyone else gets a 404.
    conversion = await session.scalar(
        select(Conversion).where(
            Conversion.id == conversion_id,
            Conversion.organization_id == ctx.organization.id,
            Conversion.user_id == ctx.user.id,
        )
    )
    if conversion is None:
        raise NotFoundError("conversion.not_found", "Conversion not found.")
    return conversion


async def _ensure_not_busy(
    session: AsyncSession, ctx: OrgContext, *, excluding: uuid.UUID | None = None
) -> None:
    """One conversion at a time per person, however many they have registered."""
    stmt = (
        select(func.count())
        .select_from(Conversion)
        .where(
            Conversion.organization_id == ctx.organization.id,
            Conversion.user_id == ctx.user.id,
            Conversion.status.in_(_ACTIVE),
        )
    )
    if excluding is not None:
        stmt = stmt.where(Conversion.id != excluding)
    if await session.scalar(stmt):
        raise ConflictError(
            "conversion.busy", "Another conversion is still running. Wait for it to finish."
        )


async def _check_may_create(
    session: AsyncSession, ctx: OrgContext, payload: ConversionCreate
) -> None:
    flags = await feature_flags.resolve(session, ctx.organization.id)
    if not flags.get("office_convert", False):
        raise PermissionDeniedError("conversion.disabled", "Converting Office files is turned off.")
    if not allowed(flags, ctx.settings):
        raise PermissionDeniedError(
            "conversion.storage_local_only",
            "This organization keeps documents on devices only, so files cannot be converted.",
        )
    if payload.mime_type not in CONVERTIBLE_TYPES:
        raise ValidationFailedError(
            "conversion.unsupported_type", f"Files of type {payload.mime_type} cannot be converted."
        )
    limit = get_settings().max_convert_size_bytes
    if payload.size_bytes > limit:
        raise ValidationFailedError(
            "conversion.too_large", f"Files to convert can be at most {limit // (1024 * 1024)} MB."
        )
    await _ensure_not_busy(session, ctx)


async def create(
    session: AsyncSession,
    ctx: OrgContext,
    *,
    payload: ConversionCreate,
    idempotency_key: str | None,
) -> tuple[Conversion, bool]:
    """Register a conversion, or return the one an earlier request with this key created."""
    scope = f"conversions.create:{ctx.organization.id}"
    if idempotency_key is not None:
        existing_id = await idempotency.claim(
            session,
            user_id=ctx.user.id,
            scope=scope,
            key=idempotency_key,
            request_hash=idempotency.fingerprint(payload),
        )
        if existing_id is not None:
            return await get(session, ctx, existing_id), True

    await _check_may_create(session, ctx, payload)
    conversion_id = uuid.uuid7()
    conversion = Conversion(
        id=conversion_id,
        organization_id=ctx.organization.id,
        user_id=ctx.user.id,
        file_name=payload.file_name,
        mime_type=payload.mime_type,
        size_bytes=payload.size_bytes,
        status=ConversionStatus.AWAITING_UPLOAD,
        input_key=input_key(ctx.organization.id, conversion_id),
        expires_at=datetime.now(UTC) + UNSTARTED_LIFETIME,
    )
    session.add(conversion)
    await session.flush()
    if idempotency_key is not None:
        await idempotency.complete(
            session,
            user_id=ctx.user.id,
            scope=scope,
            key=idempotency_key,
            resource_id=conversion.id,
        )
    return conversion, False


def upload_instructions(conversion: Conversion) -> UploadInstructions:
    ttl = get_settings().s3_presign_ttl_seconds
    presigned = get_object_storage().presign_upload(
        conversion.input_key, content_type=conversion.mime_type, expires_in=ttl
    )
    return UploadInstructions(
        url=presigned.url,
        method=presigned.method,
        headers=presigned.headers,
        expires_at=datetime.now(UTC) + timedelta(seconds=ttl),
    )


async def start(session: AsyncSession, ctx: OrgContext, conversion: Conversion) -> Conversion:
    """Check the upload arrived and queue the conversion. Starting twice is harmless."""
    if conversion.status is not ConversionStatus.AWAITING_UPLOAD:
        return conversion
    storage = get_object_storage()
    stored = await storage.stat(conversion.input_key)
    if stored is None:
        raise ConflictError(
            "conversion.upload_missing", "No uploaded file was found. Upload it, then try again."
        )
    if stored.size_bytes != conversion.size_bytes:
        await storage.delete(conversion.input_key)
        raise ValidationFailedError(
            "conversion.size_mismatch",
            f"The uploaded file is {stored.size_bytes} bytes; "
            f"{conversion.size_bytes} were declared.",
        )
    await _ensure_not_busy(session, ctx, excluding=conversion.id)
    conversion.status = ConversionStatus.QUEUED
    conversion.started_at = datetime.now(UTC)
    await session.flush()
    tasks.enqueue(session, CONVERT_TASK, conversion_id=str(conversion.id))
    return conversion


def download_link(conversion: Conversion) -> tuple[str, datetime] | None:
    if conversion.status is not ConversionStatus.DONE or conversion.output_key is None:
        return None
    ttl = get_settings().s3_presign_ttl_seconds
    stem = conversion.file_name.rsplit(".", 1)[0] or conversion.file_name
    url = get_object_storage().presign_download(
        conversion.output_key, file_name=f"{stem}.pdf", expires_in=ttl
    )
    return url, datetime.now(UTC) + timedelta(seconds=ttl)


def _local_name(mime_type: str) -> str:
    """The name the file is converted under, its ending from the declared type.

    LibreOffice picks its import filter from the ending, so the person's own
    name decides nothing: a `text/plain` file called `page.html` is read as text.
    Nor does that name reach the command line, where it could pass for an option.
    """
    return f"document.{CONVERTIBLE_TYPES[mime_type]}"


async def run(
    session_factory: async_sessionmaker[AsyncSession],
    conversion_id: uuid.UUID,
    convert: Converter = soffice_convert,
) -> None:
    """Convert one queued conversion. The input object is deleted whatever happens."""
    # Every line logged on the way, LibreOffice's warnings too, says which conversion.
    with structlog.contextvars.bound_contextvars(conversion_id=str(conversion_id)):
        await _run(session_factory, conversion_id, convert)


async def _run(
    session_factory: async_sessionmaker[AsyncSession],
    conversion_id: uuid.UUID,
    convert: Converter,
) -> None:
    async with session_scope(session_factory) as session:
        conversion = await session.get(Conversion, conversion_id, with_for_update=True)
        if conversion is None or conversion.status is not ConversionStatus.QUEUED:
            return
        conversion.status = ConversionStatus.CONVERTING
        in_key = conversion.input_key
        out_key = output_key(conversion.organization_id, conversion.id)
        name = _local_name(conversion.mime_type)

    storage = get_object_storage()
    error_code: str | None = None
    size = 0
    with tempfile.TemporaryDirectory(prefix="printerhub-convert-") as work:
        source = Path(work) / "in" / name
        out_dir = Path(work) / "out"
        source.parent.mkdir()
        out_dir.mkdir()
        try:
            try:
                await storage.download_to(in_key, source)
            except FileNotFoundError:
                # The upload is gone (deleted, or never kept): nothing to convert.
                raise ConversionFailed("conversion.unreadable") from None
            pdf = await convert(source, out_dir)
            if not pdf.is_file():
                raise ConversionFailed("conversion.unreadable")
            size = pdf.stat().st_size
            await storage.upload_from(pdf, out_key, content_type="application/pdf")
        except ConversionFailed as failure:
            error_code = failure.code
        except Exception:
            # Not the file's fault, but the person must not wait for the cleanup to free them.
            log.exception("conversion_crashed")
            error_code = "conversion.unreadable"
        finally:
            try:
                await storage.delete(in_key)
            except Exception:
                # The outcome is still recorded; the purge deletes the key with the row.
                log.exception("conversion_input_not_deleted")

    async with session_scope(session_factory) as session:
        conversion = await session.get(Conversion, conversion_id, with_for_update=True)
        if conversion is None or conversion.status is not ConversionStatus.CONVERTING:
            # Purged or given up on while converting: the PDF has no one to go to.
            if error_code is None:
                await storage.delete(out_key)
            return
        if error_code is None:
            conversion.status = ConversionStatus.DONE
            conversion.output_key = out_key
            conversion.output_size_bytes = size
        else:
            conversion.status = ConversionStatus.FAILED
            conversion.error_code = error_code
        conversion.expires_at = datetime.now(UTC) + FINISHED_LIFETIME
    log.info("conversion_finished", error_code=error_code)


async def release_storage(
    session: AsyncSession,
    *,
    organization_id: uuid.UUID | None = None,
    user_id: uuid.UUID | None = None,
) -> None:
    """Queue deletion of the files of every conversion of an organization or a person.

    Called before the organization or the account is deleted: the rows go by
    cascade, and their files would otherwise stay in the bucket.
    """
    if organization_id is None and user_id is None:
        raise ValueError("Name an organization or a user.")
    stmt = select(Conversion.input_key, Conversion.output_key)
    if organization_id is not None:
        stmt = stmt.where(Conversion.organization_id == organization_id)
    if user_id is not None:
        stmt = stmt.where(Conversion.user_id == user_id)
    keys = [key for row in (await session.execute(stmt)).all() for key in row if key is not None]
    if keys:
        tasks.enqueue(session, documents.DELETE_OBJECTS_TASK, keys=keys)


async def purge(session: AsyncSession, *, batch_size: int = 200) -> int:
    """Fail conversions whose task died, delete expired ones and their files. Returns how many."""
    now = datetime.now(UTC)
    stuck = list(
        await session.scalars(
            select(Conversion)
            .where(Conversion.status.in_(_ACTIVE), Conversion.started_at <= now - STUCK_AFTER)
            .limit(batch_size)
            .with_for_update(skip_locked=True)
        )
    )
    for conversion in stuck:
        conversion.status = ConversionStatus.FAILED
        conversion.error_code = "conversion.timed_out"
        conversion.expires_at = now + FINISHED_LIFETIME

    # An active conversion is left to the rule above, whatever its creation-time expiry says.
    expired = list(
        await session.scalars(
            select(Conversion)
            .where(Conversion.expires_at <= now, Conversion.status.not_in(_ACTIVE))
            .limit(batch_size)
            .with_for_update(skip_locked=True)
        )
    )
    keys = [
        key
        for conversion in expired
        for key in (conversion.input_key, conversion.output_key)
        if key is not None
    ]
    if expired:
        await session.execute(delete(Conversion).where(Conversion.id.in_([c.id for c in expired])))
    if keys:
        tasks.enqueue(session, documents.DELETE_OBJECTS_TASK, keys=keys)
    await session.flush()
    return len(stuck) + len(expired)
