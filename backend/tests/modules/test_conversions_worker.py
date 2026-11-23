import shutil
import stat
import uuid
from datetime import UTC, datetime, timedelta
from pathlib import Path

import pytest
import structlog
from anyio import Path as AsyncPath
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker
from structlog.testing import capture_logs

from app import worker
from app.adapters.storage.memory import MemoryStorage
from app.core.config import get_settings
from app.core.tasks import EnqueuedTask, MemoryTaskQueue
from app.modules.conversions import service as conversions
from app.modules.conversions.converter import (
    ConversionFailed,
    conversion_slot,
    soffice_convert,
)
from app.modules.conversions.models import Conversion, ConversionStatus
from app.modules.documents import service as documents
from tests.factories import create_organization, create_user

DOCX = "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
FIXTURES = Path(__file__).parent.parent / "fixtures"


@pytest.fixture(autouse=True)
def _worker_uses_the_test_transaction(
    monkeypatch: pytest.MonkeyPatch, session_factory: async_sessionmaker[AsyncSession]
) -> None:
    monkeypatch.setattr(worker, "get_session_factory", lambda: session_factory)


async def _conversion(
    session: AsyncSession,
    *,
    status: ConversionStatus = ConversionStatus.QUEUED,
    started_at: datetime | None = None,
    expires_at: datetime | None = None,
    output: bool = False,
) -> Conversion:
    owner = await create_user(session)
    organization = await create_organization(session, owner)
    conversion_id = uuid.uuid7()
    now = datetime.now(UTC)
    conversion = Conversion(
        id=conversion_id,
        organization_id=organization.id,
        user_id=owner.id,
        file_name="Report.docx",
        mime_type=DOCX,
        size_bytes=5,
        status=status,
        input_key=conversions.input_key(organization.id, conversion_id),
        output_key=conversions.output_key(organization.id, conversion_id) if output else None,
        started_at=started_at if started_at is not None else now,
        expires_at=expires_at if expires_at is not None else now + timedelta(days=1),
    )
    session.add(conversion)
    await session.flush()
    return conversion


async def _writes_pdf(source: Path, out_dir: Path) -> Path:
    pdf = out_dir / f"{source.stem}.pdf"
    await AsyncPath(pdf).write_bytes(b"%PDF-1.7 " + await AsyncPath(source).read_bytes())
    return pdf


async def test_run_marks_done_and_stores_pdf(
    session: AsyncSession,
    session_factory: async_sessionmaker[AsyncSession],
    storage: MemoryStorage,
) -> None:
    conversion = await _conversion(session)
    storage.put_bytes(conversion.input_key, b"hello")

    await conversions.run(session_factory, conversion.id, _writes_pdf)

    await session.refresh(conversion)
    assert conversion.status is ConversionStatus.DONE
    assert conversion.error_code is None
    out = conversions.output_key(conversion.organization_id, conversion.id)
    assert conversion.output_key == out
    assert storage.contents[out] == b"%PDF-1.7 hello"
    assert conversion.output_size_bytes == len(b"%PDF-1.7 hello")
    assert conversion.input_key not in storage.objects
    remaining = conversion.expires_at - datetime.now(UTC)
    assert timedelta(minutes=59) < remaining <= timedelta(hours=1)


async def test_run_marks_failed_with_code(
    session: AsyncSession,
    session_factory: async_sessionmaker[AsyncSession],
    storage: MemoryStorage,
) -> None:
    conversion = await _conversion(session)
    storage.put_bytes(conversion.input_key, b"hello")

    async def locked(_source: Path, _out_dir: Path) -> Path:
        raise ConversionFailed("conversion.password_protected")

    await conversions.run(session_factory, conversion.id, locked)

    await session.refresh(conversion)
    assert conversion.status is ConversionStatus.FAILED
    assert conversion.error_code == "conversion.password_protected"
    assert conversion.output_key is None
    assert conversion.input_key not in storage.objects


async def test_run_with_no_pdf_written_is_unreadable(
    session: AsyncSession,
    session_factory: async_sessionmaker[AsyncSession],
    storage: MemoryStorage,
) -> None:
    conversion = await _conversion(session)
    storage.put_bytes(conversion.input_key, b"hello")

    async def writes_nothing(source: Path, out_dir: Path) -> Path:
        return out_dir / f"{source.stem}.pdf"

    await conversions.run(session_factory, conversion.id, writes_nothing)

    await session.refresh(conversion)
    assert conversion.status is ConversionStatus.FAILED
    assert conversion.error_code == "conversion.unreadable"
    assert conversion.input_key not in storage.objects


async def test_run_without_the_input_is_unreadable(
    session: AsyncSession, session_factory: async_sessionmaker[AsyncSession]
) -> None:
    conversion = await _conversion(session)

    await conversions.run(session_factory, conversion.id, _writes_pdf)

    await session.refresh(conversion)
    assert conversion.status is ConversionStatus.FAILED
    assert conversion.error_code == "conversion.unreadable"


async def test_run_never_reruns_a_conversion_that_left_the_queue(
    session: AsyncSession,
    session_factory: async_sessionmaker[AsyncSession],
    storage: MemoryStorage,
) -> None:
    conversion = await _conversion(session, status=ConversionStatus.FAILED)
    storage.put_bytes(conversion.input_key, b"hello")
    called = False

    async def convert(source: Path, out_dir: Path) -> Path:
        nonlocal called
        called = True
        return await _writes_pdf(source, out_dir)

    await conversions.run(session_factory, conversion.id, convert)
    await conversions.run(session_factory, uuid.uuid7(), convert)

    assert not called
    await session.refresh(conversion)
    assert conversion.status is ConversionStatus.FAILED


async def test_worker_task_converts_with_soffice(
    session: AsyncSession,
    storage: MemoryStorage,
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
) -> None:
    conversion = await _conversion(session)
    storage.put_bytes(conversion.input_key, b"hello")
    monkeypatch.setattr(get_settings(), "soffice_path", _fake_soffice(tmp_path, _WRITES_PDF))

    await worker.convert_document({}, str(conversion.id))

    await session.refresh(conversion)
    assert conversion.status is ConversionStatus.DONE


async def test_purge_expires_done_unstarted_and_stuck(
    session: AsyncSession, task_queue: MemoryTaskQueue
) -> None:
    now = datetime.now(UTC)
    done = await _conversion(
        session,
        status=ConversionStatus.DONE,
        output=True,
        expires_at=now - timedelta(minutes=1),
    )
    unstarted = await _conversion(
        session,
        status=ConversionStatus.AWAITING_UPLOAD,
        expires_at=now - timedelta(minutes=1),
    )
    stuck = await _conversion(
        session, status=ConversionStatus.CONVERTING, started_at=now - timedelta(minutes=41)
    )
    running = await _conversion(
        session, status=ConversionStatus.CONVERTING, started_at=now - timedelta(minutes=5)
    )
    # Past its creation-time expiry while still in the queue: the stuck rule, not
    # the expiry, decides what happens to it.
    queued_late = await _conversion(
        session,
        status=ConversionStatus.QUEUED,
        started_at=now - timedelta(minutes=2),
        expires_at=now - timedelta(minutes=1),
    )
    fresh_done = await _conversion(
        session, status=ConversionStatus.DONE, output=True, expires_at=now + timedelta(minutes=30)
    )

    await worker.purge_expired_documents({})

    left = set(await session.scalars(select(Conversion.id)))
    assert done.id not in left
    assert unstarted.id not in left
    assert {stuck.id, running.id, queued_late.id, fresh_done.id} <= left
    await session.refresh(stuck)
    assert stuck.status is ConversionStatus.FAILED
    assert stuck.error_code == "conversion.timed_out"
    await session.refresh(running)
    assert running.status is ConversionStatus.CONVERTING
    deleted = {
        key
        for task in task_queue.named(documents.DELETE_OBJECTS_TASK)
        for key in task.kwargs["keys"]
    }
    assert deleted == {done.input_key, done.output_key, unstarted.input_key}


# A stand-in soffice: the last argument is the source, the one before it --outdir's value.
_WRITES_PDF = (
    'for arg; do out="$source"; source="$arg"; done; '
    'name="$(basename "$source")"; printf "%%PDF-1.7" > "$out/${name%.*}.pdf"'
)


def _fake_soffice(directory: Path, script: str) -> str:
    path = directory / "soffice"
    path.write_text(f"#!/bin/sh\n{script}\n")
    path.chmod(path.stat().st_mode | stat.S_IEXEC)
    return str(path)


@pytest.fixture
def work(tmp_path: Path) -> tuple[Path, Path]:
    source = tmp_path / "in" / "document.docx"
    source.parent.mkdir()
    source.write_bytes(b"hello")
    out_dir = tmp_path / "out"
    out_dir.mkdir()
    return source, out_dir


@pytest.mark.parametrize(
    ("script", "code"),
    [
        (
            "echo 'Error: source file could not be loaded, wrong password'; exit 0",
            "password_protected",
        ),
        ("echo 'Error: source file could not be loaded'; exit 1", "unreadable"),
        ("exit 0", "unreadable"),
        ("sleep 30", "timed_out"),
    ],
)
async def test_soffice_failures_become_codes(
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
    work: tuple[Path, Path],
    script: str,
    code: str,
) -> None:
    settings = get_settings()
    monkeypatch.setattr(settings, "soffice_path", _fake_soffice(tmp_path, script))
    monkeypatch.setattr(settings, "convert_timeout_seconds", 1)

    with pytest.raises(ConversionFailed) as raised:
        await soffice_convert(*work)

    assert raised.value.code == f"conversion.{code}"


async def test_soffice_returns_the_pdf_it_wrote(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path, work: tuple[Path, Path]
) -> None:
    monkeypatch.setattr(get_settings(), "soffice_path", _fake_soffice(tmp_path, _WRITES_PDF))

    pdf = await soffice_convert(*work)

    assert pdf == work[1] / "document.pdf"
    assert pdf.read_bytes() == b"%PDF-1.7"


@pytest.mark.libreoffice
@pytest.mark.skipif(shutil.which("soffice") is None, reason="LibreOffice is not installed")
async def test_soffice_converts_docx(tmp_path: Path) -> None:
    source = tmp_path / "in" / "hello.docx"
    source.parent.mkdir()
    shutil.copy(FIXTURES / "hello.docx", source)
    out_dir = tmp_path / "out"
    out_dir.mkdir()

    pdf = await soffice_convert(source, out_dir)

    assert pdf.read_bytes().startswith(b"%PDF")


async def test_soffice_runs_without_the_apps_settings(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path, work: tuple[Path, Path]
) -> None:
    monkeypatch.setenv("PRINTERHUB_SECRET_KEY", "not-for-libreoffice")
    monkeypatch.setenv("AWS_SECRET_ACCESS_KEY", "nor-this")
    dump = tmp_path / "env.txt"
    script = f'env > "{dump}"; {_WRITES_PDF}'
    monkeypatch.setattr(get_settings(), "soffice_path", _fake_soffice(tmp_path, script))

    await soffice_convert(*work)

    seen = dict(line.split("=", 1) for line in dump.read_text().splitlines() if "=" in line)
    assert not [key for key in seen if key.startswith("PRINTERHUB_")]
    assert set(seen) - {"PATH", "HOME", "LANG", "LC_ALL", "PWD", "SHLVL", "_"} == set()
    assert seen["HOME"] != str(Path.home())


async def test_soffice_profile_blocks_links_and_macros(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path, work: tuple[Path, Path]
) -> None:
    copy = tmp_path / "profile.xcu"
    # Copies the profile it was given before the run's directory is removed.
    script = (
        'for arg; do case "$arg" in -env:UserInstallation=file://*) '
        'profile="${arg#-env:UserInstallation=file://}";; esac; done; '
        f'cp "$profile/user/registrymodifications.xcu" "{copy}"; {_WRITES_PDF}'
    )
    monkeypatch.setattr(get_settings(), "soffice_path", _fake_soffice(tmp_path, script))

    await soffice_convert(*work)

    profile = copy.read_text()
    assert '<item oor:path="/org.openoffice.Office.Writer/Content/Update">' in profile
    assert '<item oor:path="/org.openoffice.Office.Calc/Content/Update">' in profile
    assert '<prop oor:name="BlockUntrustedRefererLinks" oor:op="fuse"><value>true' in profile
    assert '<prop oor:name="MacroSecurityLevel" oor:op="fuse"><value>3' in profile
    assert '<prop oor:name="DisableMacrosExecution" oor:op="fuse"><value>true' in profile


async def test_soffice_missing_is_logged_as_an_error(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path, work: tuple[Path, Path]
) -> None:
    missing = str(tmp_path / "no-soffice-here")
    monkeypatch.setattr(get_settings(), "soffice_path", missing)

    with capture_logs() as logs, pytest.raises(ConversionFailed) as raised:
        await soffice_convert(*work)

    assert raised.value.code == "conversion.unreadable"
    assert {"event": "conversion_converter_missing", "log_level": "error", "path": missing} in [
        {key: entry.get(key) for key in ("event", "log_level", "path")} for entry in logs
    ]


async def test_run_names_the_file_by_its_declared_type(
    session: AsyncSession,
    session_factory: async_sessionmaker[AsyncSession],
    storage: MemoryStorage,
) -> None:
    conversion = await _conversion(session)
    conversion.file_name = "page.html"
    conversion.mime_type = "text/plain"
    await session.flush()
    storage.put_bytes(conversion.input_key, b"<h1>hello</h1>")
    names: list[str] = []

    async def convert(source: Path, out_dir: Path) -> Path:
        names.append(source.name)
        return await _writes_pdf(source, out_dir)

    await conversions.run(session_factory, conversion.id, convert)

    assert names == ["document.txt"]


async def test_run_logs_carry_the_conversion_id(
    session: AsyncSession,
    session_factory: async_sessionmaker[AsyncSession],
    storage: MemoryStorage,
) -> None:
    conversion = await _conversion(session)
    storage.put_bytes(conversion.input_key, b"hello")
    bound: list[object] = []

    async def convert(source: Path, out_dir: Path) -> Path:
        bound.append(structlog.contextvars.get_contextvars().get("conversion_id"))
        return await _writes_pdf(source, out_dir)

    await conversions.run(session_factory, conversion.id, convert)

    assert bound == [str(conversion.id)]
    assert "conversion_id" not in structlog.contextvars.get_contextvars()


async def test_run_finishes_when_the_input_cannot_be_deleted(
    session: AsyncSession,
    session_factory: async_sessionmaker[AsyncSession],
    storage: MemoryStorage,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    conversion = await _conversion(session)
    storage.put_bytes(conversion.input_key, b"hello")

    async def broken_delete(_key: str) -> None:
        raise OSError("storage is down")

    monkeypatch.setattr(storage, "delete", broken_delete)

    await conversions.run(session_factory, conversion.id, _writes_pdf)

    await session.refresh(conversion)
    assert conversion.status is ConversionStatus.DONE
    assert conversion.output_key == conversions.output_key(
        conversion.organization_id, conversion.id
    )


async def test_worker_task_waits_its_turn_without_holding_a_worker_slot(
    session: AsyncSession, storage: MemoryStorage, task_queue: MemoryTaskQueue
) -> None:
    conversion = await _conversion(session)
    storage.put_bytes(conversion.input_key, b"hello")
    started_at = conversion.started_at

    async with conversion_slot() as taken:
        assert taken
        await worker.convert_document({}, str(conversion.id))

    assert task_queue.named(conversions.CONVERT_TASK) == [
        EnqueuedTask(
            conversions.CONVERT_TASK,
            {"conversion_id": str(conversion.id)},
            defer_by=timedelta(seconds=10),
        )
    ]
    await session.refresh(conversion)
    assert conversion.status is ConversionStatus.QUEUED
    assert conversion.started_at == started_at


async def test_conversion_slot_is_one_at_a_time() -> None:
    async with conversion_slot() as first, conversion_slot() as second:
        assert (first, second) == (True, False)
    async with conversion_slot() as again:
        assert again
