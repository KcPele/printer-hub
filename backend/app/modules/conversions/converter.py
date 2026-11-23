"""Turning one Office file into a PDF with LibreOffice, run as a separate process."""

import asyncio
import contextlib
import os
import resource
import signal
import tempfile
from collections.abc import Awaitable, Callable
from pathlib import Path

import structlog

from app.core.config import get_settings

log = structlog.get_logger(__name__)

# Input file and output directory in, the PDF's path out.
type Converter = Callable[[Path, Path], Awaitable[Path]]

# One LibreOffice at a time in this process: each takes hundreds of megabytes.
_SLOT = asyncio.Semaphore(1)


class ConversionFailed(Exception):
    def __init__(self, code: str) -> None:
        super().__init__(code)
        self.code = code


def _limit_memory(limit_bytes: int) -> Callable[[], None]:
    def apply() -> None:
        # Runs in the child before exec. macOS refuses to lower RLIMIT_AS; the cap
        # matters in the Linux container, so elsewhere the child runs without it.
        with contextlib.suppress(ValueError, OSError):
            resource.setrlimit(resource.RLIMIT_AS, (limit_bytes, limit_bytes))

    return apply


def _kill_group(process: asyncio.subprocess.Process) -> None:
    # soffice starts soffice.bin as a child; the whole group has to go.
    with contextlib.suppress(ProcessLookupError, PermissionError):
        os.killpg(process.pid, signal.SIGKILL)


async def soffice_convert(source: Path, out_dir: Path) -> Path:
    """Convert `source` into `out_dir` and return the PDF, or raise `ConversionFailed`."""
    settings = get_settings()
    with tempfile.TemporaryDirectory(prefix="printerhub-soffice-") as profile:
        command = [
            settings.soffice_path,
            "--headless",
            "--norestore",
            "--nolockcheck",
            # A fresh profile per run: a shared one is locked and remembers documents.
            f"-env:UserInstallation={Path(profile).as_uri()}",
            "--convert-to",
            "pdf",
            "--outdir",
            str(out_dir),
            str(source),
        ]
        async with _SLOT:
            # The time limit starts only once this conversion has the slot.
            process = await asyncio.create_subprocess_exec(
                *command,
                stdin=asyncio.subprocess.DEVNULL,
                stdout=asyncio.subprocess.PIPE,
                stderr=asyncio.subprocess.STDOUT,
                start_new_session=True,
                preexec_fn=_limit_memory(settings.convert_memory_bytes),
            )
            try:
                output, _ = await asyncio.wait_for(
                    process.communicate(), settings.convert_timeout_seconds
                )
            except TimeoutError:
                log.warning("conversion_timed_out", seconds=settings.convert_timeout_seconds)
                raise ConversionFailed("conversion.timed_out") from None
            finally:
                # Also on cancellation, and for anything soffice left running.
                _kill_group(process)
                with contextlib.suppress(ProcessLookupError):
                    await process.wait()

    text = output.decode(errors="replace")
    if "password" in text.lower():
        raise ConversionFailed("conversion.password_protected")
    pdf = out_dir / f"{source.stem}.pdf"
    if process.returncode != 0 or not pdf.is_file():
        log.warning("conversion_unreadable", exit_code=process.returncode, output=text[-500:])
        raise ConversionFailed("conversion.unreadable")
    return pdf
