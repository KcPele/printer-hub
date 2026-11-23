import uuid
from typing import Annotated

from fastapi import APIRouter, Depends, Header, Response, status

from app.core.deps import SessionDep
from app.core.errors import problem_responses
from app.core.idempotency import IDEMPOTENCY_HEADER, REPLAYED_HEADER
from app.core.permissions import Permission
from app.modules.conversions import service
from app.modules.conversions.models import Conversion
from app.modules.conversions.schemas import (
    ConversionCreate,
    ConversionCreated,
    ConversionDetail,
    ConversionRead,
)
from app.modules.organizations.deps import OrgContext, require

router = APIRouter(prefix="/organizations/{org_id}/conversions", tags=["conversions"])

Creator = Annotated[OrgContext, Depends(require(Permission.DOCUMENTS_CREATE))]


@router.post(
    "",
    status_code=status.HTTP_201_CREATED,
    responses={
        status.HTTP_200_OK: {
            "model": ConversionCreated,
            "description": "Replay of an earlier request with this key",
        },
        **problem_responses(409),
    },
)
async def create_conversion(
    payload: ConversionCreate,
    ctx: Creator,
    session: SessionDep,
    response: Response,
    idempotency_key: Annotated[
        str | None, Header(alias=IDEMPOTENCY_HEADER, min_length=1, max_length=255)
    ] = None,
) -> ConversionCreated:
    """Register an Office file to convert to PDF.

    Send the bytes to the upload URL, then call `start`.
    """
    conversion, replayed = await service.create(
        session, ctx, payload=payload, idempotency_key=idempotency_key
    )
    if replayed:
        response.status_code = status.HTTP_200_OK
        response.headers[REPLAYED_HEADER] = "true"
    return ConversionCreated(
        **ConversionRead.model_validate(conversion).model_dump(),
        upload=service.upload_instructions(conversion),
    )


@router.post("/{conversion_id}/start", responses=problem_responses(409))
async def start_conversion(
    conversion_id: uuid.UUID, ctx: Creator, session: SessionDep
) -> ConversionRead:
    """Queue the conversion once the file is uploaded. Starting twice is harmless."""
    conversion = await service.get(session, ctx, conversion_id)
    return ConversionRead.model_validate(await service.start(session, ctx, conversion))


def _detail(conversion: Conversion) -> ConversionDetail:
    link = service.download_link(conversion)
    return ConversionDetail(
        **ConversionRead.model_validate(conversion).model_dump(),
        download_url=link[0] if link else None,
        download_expires_at=link[1] if link else None,
    )


@router.get("/{conversion_id}")
async def get_conversion(
    conversion_id: uuid.UUID, ctx: Creator, session: SessionDep, response: Response
) -> ConversionDetail:
    """Where the conversion stands; once done, a short-lived link to the PDF."""
    response.headers["Cache-Control"] = "no-store"
    return _detail(await service.get(session, ctx, conversion_id))
