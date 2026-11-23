"""Moving bytes between object storage and local files, for the worker."""

import uuid
from pathlib import Path

import pytest

from app.adapters.storage.memory import MemoryStorage
from app.adapters.storage.s3 import S3Storage


async def test_memory_round_trip(tmp_path: Path) -> None:
    storage = MemoryStorage()
    storage.put_bytes("in/a.docx", b"hello")

    target = tmp_path / "a.docx"
    await storage.download_to("in/a.docx", target)
    assert target.read_bytes() == b"hello"

    source = tmp_path / "out.pdf"
    source.write_bytes(b"%PDF-1.7 done")
    await storage.upload_from(source, "out/a.pdf", content_type="application/pdf")

    assert storage.objects["out/a.pdf"] == len(b"%PDF-1.7 done")
    info = await storage.stat("out/a.pdf")
    assert info is not None
    assert info.size_bytes == len(b"%PDF-1.7 done")
    copy = tmp_path / "copy.pdf"
    await storage.download_to("out/a.pdf", copy)
    assert copy.read_bytes() == b"%PDF-1.7 done"


async def test_memory_download_missing_raises(tmp_path: Path) -> None:
    with pytest.raises(FileNotFoundError):
        await MemoryStorage().download_to("nope", tmp_path / "x")


@pytest.mark.integration
async def test_s3_round_trip(tmp_path: Path) -> None:
    storage = S3Storage(
        bucket="printerhub-test",
        region="us-east-1",
        access_key="printerhub",
        secret_key="printerhub-dev-secret",
        endpoint_url="http://localhost:9000",
    )
    await storage.ensure_bucket()
    key = f"tests/{uuid.uuid4()}"
    source = tmp_path / "up.pdf"
    source.write_bytes(b"%PDF-1.7 pretend")

    await storage.upload_from(source, key, content_type="application/pdf")
    target = tmp_path / "down.pdf"
    await storage.download_to(key, target)
    assert target.read_bytes() == b"%PDF-1.7 pretend"

    await storage.delete(key)
    with pytest.raises(FileNotFoundError):
        await storage.download_to(key, tmp_path / "gone.pdf")
