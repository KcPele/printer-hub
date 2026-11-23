# Office to PDF, and Printing Any File — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The backend converts Office files to PDF with LibreOffice; the app prints any file (converting Office files first) and offers a "To PDF" tool.

**Architecture:** A temporary `conversions` resource on the backend: the phone uploads by signed link, the embedded arq worker runs `soffice` one at a time and writes the PDF to storage, the phone polls and downloads. In the app, `DocumentsRepository.convertToPdf` does that round trip; `PrintCubit` and a new `ConvertCubit` use it; the result is kept through `Library` as source `converted_pdf`. A file that is not converted can be sent to the printer as it is.

**Tech Stack:** FastAPI, SQLAlchemy, arq, S3/MinIO, LibreOffice headless; Flutter, bloc, the generated Dart client.

**Spec:** `docs/superpowers/specs/2026-11-21-office-to-pdf-design.md`

## Global Constraints

- Convertible types (extension → MIME), the same list on both sides:
  `doc application/msword`, `docx application/vnd.openxmlformats-officedocument.wordprocessingml.document`, `odt application/vnd.oasis.opendocument.text`, `rtf application/rtf`, `txt text/plain`, `xls application/vnd.ms-excel`, `xlsx application/vnd.openxmlformats-officedocument.spreadsheetml.sheet`, `ods application/vnd.oasis.opendocument.spreadsheet`, `csv text/csv`, `ppt application/vnd.ms-powerpoint`, `pptx application/vnd.openxmlformats-officedocument.presentationml.presentation`, `odp application/vnd.oasis.opendocument.presentation`.
- Error codes (API contract): `conversion.disabled`, `conversion.unsupported_type`, `conversion.too_large`, `conversion.storage_local_only`, `conversion.busy`, `conversion.upload_missing`, `conversion.timed_out`, `conversion.password_protected`, `conversion.unreadable`.
- Settings and defaults: `PRINTERHUB_MAX_CONVERT_SIZE_BYTES=52428800`, `PRINTERHUB_CONVERT_TIMEOUT_SECONDS=120`, `PRINTERHUB_CONVERT_MEMORY_BYTES=1073741824`, `PRINTERHUB_SOFFICE_PATH=soffice`.
- A done conversion expires 1 hour after it finishes; one never started, 1 day after creation; one still `queued`/`converting` 40 minutes after start is failed with `conversion.timed_out`.
- Feature flag `office_convert`, on by default, "Convert Office files to PDF on the server."
- New document source `converted_pdf` in backend `DocumentSource`, app `DocumentSources`, and `DocumentWords.source`.
- The app polls every 1.5 s. The "Convert" answer to the one-time question is remembered on the phone; no other answer is.
- Backend: `make check` passes. App: `make app-check` passes (100% line coverage). `make openapi` after any route or schema change; commit the three generated outputs.
- Commits: Conventional Commits, explicit paths with `git add`, no AI co-author trailer.

## Review Focus

1. **A file with no extension, or an upper-case one (`REPORT.DOCX`)** — type comes from the lower-cased extension; no extension is `application/octet-stream` and is offered "Send anyway", never a crash. Test in Task 7.
2. **The person leaves the print screen mid-conversion** — polling stops when the cubit closes; nothing is emitted after `close`. Test in Task 9.
3. **LibreOffice exits 0 but writes no PDF** (it does this for some unreadable files) — the conversion fails `conversion.unreadable`, not `done` with a missing object. Test in Task 3.
4. **The workspace changes `office_convert` off between choosing and converting** — the API's `conversion.disabled` becomes words and the print screen falls back to "Send as it is". Test in Task 9.
5. **Two conversions started from two screens** — the second gets `conversion.busy`, worded, and the first carries on. Test in Task 2 (API) and Task 10 (words).

---

### Task 1: Storage can move bytes for the worker

**Files:**
- Modify: `backend/app/adapters/storage/base.py`, `memory.py`, `s3.py`
- Test: `backend/tests/adapters/test_storage.py` (create if absent; S3 case marked `integration`)

**Interfaces:**
- Produces on `ObjectStorage`: `async def download_to(self, key: str, path: Path) -> None` (raises `FileNotFoundError` when missing) and `async def upload_from(self, path: Path, key: str, *, content_type: str) -> None`.
- `MemoryStorage` gains `contents: dict[str, bytes]`; `upload_from` sets both `objects[key]` (size) and `contents[key]`; `download_to` writes `contents[key]`. A new `put_bytes(key: str, data: bytes) -> None` simulates a client upload with content. Existing `put(key, size)` unchanged.

- [ ] **Step 1: Write the failing tests** — `test_memory_round_trip` (put_bytes → download_to → file bytes equal; upload_from → `objects[key] == len`), `test_memory_download_missing_raises`, and `test_s3_round_trip` (`@pytest.mark.integration`).
- [ ] **Step 2: Run** `cd backend && uv run pytest tests/adapters/test_storage.py -v` — Expected: FAIL (no attribute `download_to`).
- [ ] **Step 3: Implement** in all three files; S3 uses `download_file`/`upload_file` via `to_thread.run_sync`, mapping a 404 to `FileNotFoundError`.
- [ ] **Step 4: Run** the tests — Expected: PASS (integration skipped without MinIO).
- [ ] **Step 5: Commit** `feat(storage): download objects to files and upload them back`

### Task 2: The `conversions` module and its API

**Files:**
- Create: `backend/app/modules/conversions/{__init__,models,schemas,service,router}.py`
- Modify: `backend/app/models.py`, `backend/app/api.py`, `backend/app/core/config.py`, `backend/.env.example`, `backend/app/modules/feature_flags/seed.py`, `backend/app/modules/feature_flags/router.py`, `backend/app/modules/documents/models.py` (add `CONVERTED_PDF = "converted_pdf"`)
- Create: migration via `make migration m="conversions"`
- Test: `backend/tests/modules/test_conversions.py`

**Interfaces:**
- Consumes: Task 1 storage; `tasks.enqueue`, `idempotency`, `feature_flags.service.is_enabled`, `require(Permission.DOCUMENTS_CREATE)`.
- Produces:
  - `ConversionStatus(StrEnum)`: `awaiting_upload, queued, converting, done, failed`.
  - `Conversion` table as in the spec, plus `started_at: datetime | None`. Storage keys `organizations/{org}/conversions/{id}/in` and `.../out.pdf`.
  - `CONVERTIBLE_TYPES: dict[str, str]` (MIME → extension) in `schemas.py`, from Global Constraints.
  - `service.CONVERT_TASK = "convert_document"`.
  - `service.allowed(flags: dict[str, bool], settings: OrganizationSettings) -> bool` — `office_convert` and `cloud_documents` on and storage mode not `local_only`.
  - Endpoints (function names are operation IDs): `create_conversion` `POST /organizations/{org_id}/conversions` → `ConversionCreated` (`ConversionRead` + `upload: UploadInstructions`), 201/200-replay with `Idempotency-Key`; `start_conversion` `POST .../{id}/start` → `ConversionRead`; `get_conversion` `GET .../{id}` → `ConversionRead` with `download_url: str | None`, `download_expires_at: datetime | None` set only when `done`.
  - `ConversionRead` fields: `id, file_name, mime_type, size_bytes, status, error_code, created_at`.
- `get_feature_flags` returns `office_convert` as `service.allowed(...)`, so the app needs to know nothing about storage mode.

- [ ] **Step 1: Write the failing tests** (through `client`, `storage`, `task_queue`):
  - `test_create_returns_upload_and_awaits_it` — status `awaiting_upload`, `upload.url` set.
  - `test_create_refuses` parametrized: unknown type → 422 `conversion.unsupported_type`; size `52428801` → `conversion.too_large`; flag off → 403 `conversion.disabled`; org `local_only` → 403 `conversion.storage_local_only`; `cloud_documents` off → `conversion.storage_local_only`.
  - `test_create_is_idempotent` — same key returns the same id with 200.
  - `test_start_without_upload_is_conflict` — 409 `conversion.upload_missing`.
  - `test_start_queues_once` — after `storage.put_bytes`, start twice: status `queued`, `task_queue.named("convert_document")` has one entry with `conversion_id` as a string.
  - `test_second_active_conversion_is_busy` — while one is `queued`, a new create → 409 `conversion.busy`.
  - `test_get_done_has_link` — set row `done` + `output_key`; `download_url` present. Not done → null.
  - `test_other_member_or_org_gets_404`.
  - `test_feature_flags_report_office_convert_off_when_local_only`.
- [ ] **Step 2: Run** `uv run pytest tests/modules/test_conversions.py -v` — Expected: FAIL (404 route).
- [ ] **Step 3: Implement** the four files, settings, the flag, the source enum member, mount and import; `make migration m="conversions"` and read the file (index on `(organization_id, user_id, status)`, `ix_conversions_expires_at`).
- [ ] **Step 4: Run** the tests, then `make check` — Expected: PASS.
- [ ] **Step 5: `make openapi`**, commit `feat(conversions): API to convert Office files to PDF` with the module, migration, `openapi.json`, `packages/api-client/src/schema.d.ts`, `printerhub/packages/api_client/lib/src/generated/`.

### Task 3: The worker converts, and cleans up

**Files:**
- Create: `backend/app/modules/conversions/converter.py`
- Modify: `backend/app/modules/conversions/service.py`, `backend/app/worker.py`
- Test: `backend/tests/modules/test_conversions_worker.py`, fixture `backend/tests/fixtures/hello.docx` (a one-paragraph file made with LibreOffice)

**Interfaces:**
- Consumes: Task 1, Task 2.
- Produces:
  - `converter.py`: `class ConversionFailed(Exception)` with `code: str`; `Converter = Callable[[Path, Path], Awaitable[Path]]` (input file, output dir → PDF path); `async def soffice_convert(source: Path, out_dir: Path) -> Path` — the command line from the spec, fresh `-env:UserInstallation` per call, `start_new_session=True`, `preexec_fn` setting `RLIMIT_AS`, `asyncio.wait_for(..., timeout)`; on timeout kill the process group and raise `conversion.timed_out`; exit 0 with no PDF → `conversion.unreadable`; output mentioning a password → `conversion.password_protected`; anything else non-zero → `conversion.unreadable`.
  - `_SLOT = asyncio.Semaphore(1)` in `converter.py`; the timeout starts inside it.
  - `service.async def run(session_factory, conversion_id: uuid.UUID, convert: Converter = soffice_convert) -> None` — marks `converting`, downloads, converts, uploads `out.pdf`, `done` + `expires_at = now + 1h`; on `ConversionFailed` marks `failed` with its code; always deletes the input object and the temp dir.
  - `service.async def purge(session) -> int` — the three expiry rules in Global Constraints; queues object deletion with the existing `DELETE_OBJECTS_TASK`.
  - `worker.py`: `convert_document(_ctx, conversion_id: str)` registered with `func(convert_document, timeout=1800)`; `purge_expired_records` calls `conversions.purge`.

- [ ] **Step 1: Write the failing tests** with a stand-in `Converter`:
  - `test_run_marks_done_and_stores_pdf` — `storage.contents` has `out.pdf`, input gone.
  - `test_run_marks_failed_with_code` — stand-in raises `ConversionFailed("conversion.password_protected")`.
  - `test_run_with_no_pdf_written_is_unreadable` — stand-in returns a path that does not exist.
  - `test_purge_expires_done_unstarted_and_stuck` — three rows, one per rule.
  - `test_soffice_converts_docx` — `@pytest.mark.libreoffice`, skipped when `shutil.which("soffice")` is None; converts `hello.docx`, PDF starts with `%PDF`.
  - Register the `libreoffice` marker in `pyproject.toml`.
- [ ] **Step 2: Run** `uv run pytest tests/modules/test_conversions_worker.py -v` — Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** the tests and `make check` — Expected: PASS (the libreoffice test passes where `soffice` is installed, skips elsewhere).
- [ ] **Step 5: Commit** `feat(conversions): convert in the worker with LibreOffice`

### Task 4: LibreOffice in the container

**Files:**
- Modify: `backend/Dockerfile`, `docs/deployment.md`

- [ ] **Step 1:** In the runtime stage, `apt-get install --no-install-recommends` the Writer, Calc, Impress `-nogui` packages (fall back to the plain ones if trixie lacks them) and `fonts-dejavu fonts-liberation2 fonts-crosextra-carlito fonts-crosextra-caladea`; clean apt lists; set `HOME=/tmp` for the `app` user.
- [ ] **Step 2: Build** `docker build -t printerhub-api backend` — Expected: success; `docker run --rm --entrypoint soffice printerhub-api --version` prints a version.
- [ ] **Step 3: Check** `docker run --rm -v $PWD/backend/tests/fixtures:/f --entrypoint sh printerhub-api -c 'cd /tmp && soffice --headless --convert-to pdf /f/hello.docx && ls -l hello.pdf'` — Expected: a PDF.
- [ ] **Step 4:** Record the image size before and after, and the new settings, in `docs/deployment.md`.
- [ ] **Step 5: Commit** `build(api): install LibreOffice for conversions`

### Task 5: A file can be sent to the printer as it is

**Files:**
- Modify: `printerhub/packages/printer_protocols/lib/src/ipp/print_format.dart`, `printerhub/packages/connection_engine/lib/src/print_runner.dart`, `backend/simulator/` (only if the check in Step 1 fails), `docs/printer-compatibility.md`
- Test: `printerhub/packages/printer_protocols/test/src/ipp/print_format_test.dart`, `printerhub/packages/connection_engine/test/src/print_runner_test.dart`

**Interfaces:**
- Produces: `choosePrintFormat(printer, {required String sourceType, bool color = true, bool asIs = false})` — with `asIs`, returns `DirectFormat(sourceType)` when listed, else `DirectFormat('application/octet-stream')`, never null. `PrintDocument` gains `final bool asIs` (default `false`), passed through. A job the printer refuses with `clientErrorDocumentFormatNotSupported` ends with `print.format_not_supported`.

- [ ] **Step 1: Check the simulator** refuses a format missing from `document_formats` with `client-error-document-format-not-supported` and accepts `application/octet-stream` when listed. If not, add it with a simulator test.
- [ ] **Step 2: Write the failing tests** — `asIs sends the listed type`, `asIs falls back to octet-stream`, and in the runner `a refused format fails print.format_not_supported`.
- [ ] **Step 3: Run** `cd printerhub/packages/printer_protocols && very_good test` (and `connection_engine`) — Expected: FAIL.
- [ ] **Step 4: Implement.**
- [ ] **Step 5: Run** both packages' tests, `make app-simulator-test` — Expected: PASS.
- [ ] **Step 6:** Add a line to `docs/printer-compatibility.md`: files the app cannot draw go as their own type or `application/octet-stream`; many printers print `text/plain` and refuse Office files.
- [ ] **Step 7: Commit** `feat(print): send a file to the printer as it is`

### Task 6: The repository converts a file

**Files:**
- Modify: `printerhub/packages/documents_repository/lib/src/documents_repository.dart`
- Create: `printerhub/packages/documents_repository/lib/src/conversion.dart`, exported from `documents_repository.dart`
- Test: `printerhub/packages/documents_repository/test/src/conversion_test.dart`, `test/live_test.dart`

**Interfaces:**
- Consumes: Task 2's generated `api.conversions.createConversion / startConversion / getConversion`.
- Produces:
  - `sealed class ConversionProgress`: `ConversionSending`, `ConversionWorking`, `ConversionDone(File pdf)`, `ConversionFailed(String code)`.
  - `Stream<ConversionProgress> convertToPdf({required String organizationId, required File file, required String name, required String mimeType, Duration every = const Duration(milliseconds: 1500)})` — create (with idempotency key) → upload → start → poll until `done`/`failed` → download into `<directory>/<id>/<name without ending>.pdf`. An `ApiException` becomes `ConversionFailed(error.code)`, a `TransferFailed` becomes `ConversionFailed('conversion.transfer')`. Cancelling the subscription stops polling.

- [ ] **Step 1: Write the failing tests** on the existing fake client and fake transfer: sends, polls through `queued`→`converting`→`done`, yields the downloaded file; a `failed` status yields its code; a 403 on create yields `conversion.disabled`; cancelling after `ConversionWorking` makes no further request.
- [ ] **Step 2: Run** `very_good test` in the package — Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4:** Add to `live_test.dart`: convert `hello.docx` against the local backend, skipped when the backend reports `office_convert` off or the conversion fails `conversion.unreadable` because `soffice` is absent.
- [ ] **Step 5: Run** the package tests — Expected: PASS, 100% coverage.
- [ ] **Step 6: Commit** `feat(documents): convert a file to PDF through the API`

### Task 7: The app takes any file

**Files:**
- Modify: `printerhub/lib/print/documents.dart`, `printerhub/lib/print/cubit/incoming_cubit.dart`, `printerhub/lib/print/platform/` picker (any file for `pick`), `printerhub/lib/documents/document_actions.dart` (`canPrintDocument`), `printerhub/ios/Runner/Info.plist` (`public.data`), `printerhub/android/app/src/main/AndroidManifest.xml` (`*/*` for `VIEW` and `SEND`)
- Test: `printerhub/test/print/documents_test.dart`, `printerhub/test/print/cubit/incoming_cubit_test.dart`, `printerhub/test/documents/document_actions_test.dart`

**Interfaces:**
- Produces on `PickedDocument`: `String get mimeType` (non-null; lower-cased extension; Global Constraints table plus pdf/jpeg/png; else `application/octet-stream`), `bool get isOffice` (in the convertible table), `bool get drawable` (PDF, JPEG, PNG). `PrintProblem.unsupportedFile` is removed.

- [ ] **Step 1: Write the failing tests** — `REPORT.DOCX` is Word and `isOffice`; `notes` (no extension) is octet-stream, not drawable; `IncomingCubit` emits a `.zip`; `canPrintDocument` is true for a `.docx` when a printer prints.
- [ ] **Step 2: Run** `very_good test test/print test/documents` — Expected: FAIL.
- [ ] **Step 3: Implement**, removing every `mimeType!` and null check that no longer applies.
- [ ] **Step 4: Run** the tests — Expected: PASS.
- [ ] **Step 5: Commit** `feat(print): accept any file`

### Task 8: The question asked once

**Files:**
- Modify: `printerhub/packages/preferences_repository/lib/src/preferences_repository.dart`
- Create: `printerhub/lib/convert/view/convert_question.dart`
- Test: the package's test file, `printerhub/test/convert/view/convert_question_test.dart`

**Interfaces:**
- Produces: `bool get convertAgreed`, `Future<void> agreeToConvert()` on `PreferencesRepository`. `Future<ConvertAnswer?> askToConvert(BuildContext context, {required bool inPrint})` showing a sheet built from `app_ui` widgets; `enum ConvertAnswer { convert, asIs }`. "Convert" calls `agreeToConvert`; with `inPrint: false` the second button reads "Cancel" and returns null.

- [ ] **Step 1: Write the failing tests** — the preference persists; the sheet returns each answer and records only "Convert".
- [ ] **Step 2: Run** — Expected: FAIL.
- [ ] **Step 3: Implement**, strings in `app_en.arb`: title "Make a PDF on our server?", body "To print this file, PrinterHub sends it to its server to be made into a PDF. It is deleted within an hour.", buttons "Convert", "Send as it is", "Cancel".
- [ ] **Step 4: Run** — Expected: PASS.
- [ ] **Step 5: Commit** `feat(convert): ask once before a file leaves the phone`

### Task 9: Printing converts, or sends as it is

**Files:**
- Modify: `printerhub/lib/print/cubit/print_cubit.dart`, `printerhub/lib/print/view/print_page.dart`, `printerhub/lib/print/print_words.dart`, `printerhub/lib/print/print.dart` wiring, `printerhub/lib/l10n/arb/app_en.arb`, `printerhub/lib/errors/error_messages.dart`
- Test: `printerhub/test/print/cubit/print_cubit_test.dart`, `printerhub/test/print/view/print_page_test.dart`, `printerhub/test/helpers/` (`TestBackend` answers the three conversion routes)

**Interfaces:**
- Consumes: Tasks 5–8; `KeepFile`; `FeaturesCubit.enabled('office_convert')` passed in as `bool canConvert`.
- Produces: `PrintStep.converting`; `PrintState.asIs` (bool) and `PrintState.converted` (failure code or null); `PrintCubit` methods `Future<void> convert()` and `void sendAsIs()`. `PrintCubit` takes `DocumentsRepository`, `KeepFile`, and `bool canConvert`.
- Rules: drawable → as today. `isOffice && canConvert` → the page asks (Task 8) unless agreed, then `convert()`: `converting` → on `ConversionDone` keep it (`source: converted_pdf`) and continue as for a PDF; on `ConversionFailed` → `ready` with `asIs: true` and the code worded. Otherwise → `ready` with `asIs: true`, no preview, page ranges hidden, the note "This printer may not print this kind of file", and the button "Send anyway". `asIs` passes `PrintDocument(asIs: true)`; the job is started with `pageCount: null`.

- [ ] **Step 1: Write the failing tests** — Office + agreed converts and reaches `ready` with a preview and a kept `converted_pdf`; failure falls back to `asIs` with the code; `.zip` goes straight to `asIs`; closing during `converting` emits nothing after; `conversion.disabled` mid-way falls back to `asIs`; the page shows "Send anyway" and hides page ranges.
- [ ] **Step 2: Run** `very_good test test/print` — Expected: FAIL.
- [ ] **Step 3: Implement**; words for every conversion code in `error_messages.dart` (`conversion.busy`: "Another file is being converted. Try again in a moment.", `conversion.password_protected`: "This file is locked with a password.", `conversion.unreadable`: "This file couldn't be read.", `conversion.timed_out`: "This file took too long to convert.", `conversion.too_large`: "Files can be at most 50 MB.", the rest: "This file can't be converted here.").
- [ ] **Step 4: Run** the tests — Expected: PASS.
- [ ] **Step 5: Commit** `feat(print): print Office files as PDFs and anything else as it is`

### Task 10: The "To PDF" tool

**Files:**
- Create: `printerhub/lib/tools/cubit/convert_cubit.dart`, `printerhub/lib/tools/view/convert_page.dart`
- Modify: `printerhub/lib/tools/tool_list.dart`, `printerhub/lib/app/router/app_router.dart` (`AppRoutes.convert`), `printerhub/lib/documents/document_actions.dart`, `printerhub/lib/documents/document_sources.dart`, `printerhub/lib/documents/document_words.dart`, `printerhub/lib/tools/tool_words.dart`, `app_en.arb`
- Test: mirrors under `printerhub/test/tools/` and `test/documents/`

**Interfaces:**
- Consumes: Tasks 6, 8; `ToolState`, `ToolScaffold`, `MadeFiles`, `RecentDocuments(made: ...)`.
- Produces: `ConvertCubit extends Cubit<ToolState>` with `choose()` (any file via `DocumentPicker.pick`) and `start(PickedDocument)`; a non-Office file fails `tools.not_office` ("Choose a Word, Excel, PowerPoint or text file."). `DocumentSources.convertedPdf = 'converted_pdf'`, added to `all`. Tile "To PDF" / "Word, Excel and PowerPoint as a PDF", `Icons.picture_as_pdf_outlined`, shown when `office_convert` is enabled. `documentTools` offers it for an `isOffice` document.

- [ ] **Step 1: Write the failing tests** — converts and keeps with `converted_pdf`; non-Office fails `tools.not_office`; the page asks once (Cancel leaves it idle); the tile shows only with the flag; `documentTools` offers it for `.docx` and not `.pdf`.
- [ ] **Step 2: Run** — Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `make app-check` — Expected: PASS, 100% coverage; check the page in all three themes, light and dark, in the gallery.
- [ ] **Step 5: Commit** `feat(tools): To PDF converts Office files`

### Task 11: Words outside the code

**Files:**
- Modify: `frontend/src/routes/privacy.tsx`, `docs/play-store.md`, `docs/feature-candidates.md`, `CLAUDE.md`

- [ ] **Step 1:** Privacy policy: Office files chosen for printing or "To PDF" are sent to the server to be converted and deleted within an hour; every other file still goes from the phone to the printer only. Play data-safety: files are collected for app functionality, not shared, deleted after processing.
- [ ] **Step 2:** `feature-candidates.md`: Office → PDF built; PDF → Office still out. `CLAUDE.md`: one line on `convertToPdf`/`ConvertCubit`/`PrintState.asIs`, one on the backend `conversions` module and its worker.
- [ ] **Step 3: Run** `cd frontend && npm run check && npm run typecheck`, `make check`, `make app-check` — Expected: all pass.
- [ ] **Step 4: Commit** `docs: Office files are converted on the server`

Release order: the privacy policy (Task 11) is live before an app build containing Tasks 8–10 is published.
