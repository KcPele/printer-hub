"""Turning one Office file into a PDF with LibreOffice, run as a separate process."""

import asyncio
import contextlib
import os
import resource
import signal
import tempfile
from collections.abc import AsyncIterator, Awaitable, Callable
from pathlib import Path

import structlog

from app.core.config import get_settings

log = structlog.get_logger(__name__)

# Input file and output directory in, the PDF's path out.
type Converter = Callable[[Path, Path], Awaitable[Path]]

# One LibreOffice at a time in this process: each takes hundreds of megabytes.
_SLOT = asyncio.Semaphore(1)

# The settings each run's fresh profile starts with, as LibreOffice's own
# registrymodifications.xcu. A document is converted, never trusted:
# - Writer and Calc never update links on loading (Writer: 0 always, 1 on
#   request, 2 never; Calc: 0 always, 1 never, 2 on request), so a linked
#   section or sheet cannot pull a file from this machine into the PDF.
# - BlockUntrustedRefererLinks: nothing the document points at is fetched,
#   since no location is trusted. This is what stops a linked picture in a
#   .docx or .odt reaching out over the network.
# - Macros: Very High security (3), no trusted locations, and none run at all.
# The paths are LibreOffice's (officecfg/registry/schema), checked against 25.2.
_PROFILE = """<?xml version="1.0" encoding="UTF-8"?>
<oor:items xmlns:oor="http://openoffice.org/2001/registry" \
xmlns:xs="http://www.w3.org/2001/XMLSchema" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
<item oor:path="/org.openoffice.Office.Writer/Content/Update">\
<prop oor:name="Link" oor:op="fuse"><value>2</value></prop></item>
<item oor:path="/org.openoffice.Office.Calc/Content/Update">\
<prop oor:name="Link" oor:op="fuse"><value>1</value></prop></item>
<item oor:path="/org.openoffice.Office.Common/Security/Scripting">\
<prop oor:name="BlockUntrustedRefererLinks" oor:op="fuse"><value>true</value></prop></item>
<item oor:path="/org.openoffice.Office.Common/Security/Scripting">\
<prop oor:name="MacroSecurityLevel" oor:op="fuse"><value>3</value></prop></item>
<item oor:path="/org.openoffice.Office.Common/Security/Scripting">\
<prop oor:name="DisableMacrosExecution" oor:op="fuse"><value>true</value></prop></item>
<item oor:path="/org.openoffice.Office.Common/Security/Scripting">\
<prop oor:name="SecureURL" oor:op="fuse"><value/></prop></item>
</oor:items>
"""


class ConversionFailed(Exception):
    def __init__(self, code: str) -> None:
        super().__init__(code)
        self.code = code


@contextlib.asynccontextmanager
async def conversion_slot() -> AsyncIterator[bool]:
    """The one conversion slot: True with it taken, False when another has it. Never waits."""
    if _SLOT.locked():
        yield False
        return
    # A free semaphore is taken without yielding to another task, so the
    # check above and this are one step.
    await _SLOT.acquire()
    try:
        yield True
    finally:
        _SLOT.release()


def _environment(home: Path) -> dict[str, str]:
    # Only what LibreOffice needs: none of the app's settings, which hold its secrets.
    return {
        "PATH": os.environ.get("PATH", os.defpath),
        "HOME": str(home),
        "LANG": "C.UTF-8",
        "LC_ALL": "C.UTF-8",
    }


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
    """Convert `source` into `out_dir` and return the PDF, or raise `ConversionFailed`.

    The caller holds `conversion_slot()`: one LibreOffice at a time.
    """
    settings = get_settings()
    with tempfile.TemporaryDirectory(prefix="printerhub-soffice-") as profile:
        user = Path(profile) / "user"
        user.mkdir()
        (user / "registrymodifications.xcu").write_text(_PROFILE)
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
        try:
            process = await asyncio.create_subprocess_exec(
                *command,
                stdin=asyncio.subprocess.DEVNULL,
                stdout=asyncio.subprocess.PIPE,
                stderr=asyncio.subprocess.STDOUT,
                start_new_session=True,
                preexec_fn=_limit_memory(settings.convert_memory_bytes),
                env=_environment(Path(profile)),
                cwd=profile,
            )
        except FileNotFoundError:
            # The image is missing LibreOffice: no conversion can work until it is fixed.
            log.error("conversion_converter_missing", path=settings.soffice_path)
            raise ConversionFailed("conversion.unreadable") from None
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
