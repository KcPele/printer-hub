import uuid
from datetime import datetime

from pydantic import ConfigDict, Field

from app.core.schemas import ApiModel
from app.modules.conversions.models import ConversionStatus
from app.modules.documents.schemas import UploadInstructions

# MIME type -> file extension. LibreOffice picks its import filter from the extension.
CONVERTIBLE_TYPES: dict[str, str] = {
    "application/msword": "doc",
    "application/vnd.openxmlformats-officedocument.wordprocessingml.document": "docx",
    "application/vnd.oasis.opendocument.text": "odt",
    "application/rtf": "rtf",
    "text/plain": "txt",
    "application/vnd.ms-excel": "xls",
    "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet": "xlsx",
    "application/vnd.oasis.opendocument.spreadsheet": "ods",
    "text/csv": "csv",
    "application/vnd.ms-powerpoint": "ppt",
    "application/vnd.openxmlformats-officedocument.presentationml.presentation": "pptx",
    "application/vnd.oasis.opendocument.presentation": "odp",
}


class ConversionCreate(ApiModel):
    file_name: str = Field(min_length=1, max_length=255)
    mime_type: str = Field(max_length=127)
    size_bytes: int = Field(ge=1)


class ConversionRead(ApiModel):
    model_config = ConfigDict(from_attributes=True)

    id: uuid.UUID
    file_name: str
    mime_type: str
    size_bytes: int
    status: ConversionStatus
    error_code: str | None
    created_at: datetime


class ConversionCreated(ConversionRead):
    upload: UploadInstructions


class ConversionDetail(ConversionRead):
    download_url: str | None = Field(description="Set once the conversion is done")
    download_expires_at: datetime | None
