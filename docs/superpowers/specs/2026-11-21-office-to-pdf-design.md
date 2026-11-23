# Office to PDF, and printing any file

Written 2026-11-21. Agreed with the owner in conversation; calls marked *(builder's call)* were filled in and not discussed.

## Why

Most printers take PDF and pictures, not Word, Excel, or PowerPoint. Someone who was emailed a `.docx` cannot print it from PrinterHub today: the app turns the file away before a printer is asked. The phone cannot lay out an Office file itself, so the backend converts it with LibreOffice.

Two ways in, one conversion behind both:

1. **Printing.** Any file can be chosen or shared into the app and printed. An Office file is turned into a PDF first, so every printer can print it.
2. **A tool.** "To PDF" on the Tools screen: choose a file, get a PDF, then do with it anything a PDF allows (print, sign, lock, merge, take pages, several to a sheet, share).

## Goals

- Office → PDF on the backend, for: `.doc .docx .odt .rtf .txt .xls .xlsx .ods .csv .ppt .pptx .odp`.
- Any file can be sent to a printer. Nothing is blocked by the app: where it is unlikely to work, the person decides, and a printer's refusal is said in words.
- The PDF made is kept in the Library like everything else the app makes, and opens in `DocumentViewPage` with every tool `documentTools` offers a PDF.

## Non-goals

- PDF → Word, Excel, or PowerPoint. LibreOffice imports a PDF as a drawing of loose text boxes; that is not an editable document. The greyed "To Word / To Excel / To PowerPoint" tiles stay greyed.
- Office → Office (`.doc` → `.docx`). LibreOffice can, nobody asked.
- A separate converter service. One container stays the whole backend.

## Anti-goals

- A file reaching the server without the person being told. The first conversion on a phone says the file is sent to the server to be converted.
- A stuck or hostile file taking the API down. One conversion at a time, a time limit, a size limit, macros never run.
- Breaking "a document's file never passes through the API": files go phone → storage → worker → storage → phone by signed links.

## Approaches considered

| | How | Trade-off |
|---|---|---|
| **A. Background conversion in the current container (chosen)** | Phone uploads to storage by a signed link, asks the API to convert; the embedded worker runs LibreOffice and writes the PDF to storage; the phone polls and downloads it | Keeps the file rule and one container. The image grows (~400–600 MB) and a conversion shares the API's memory |
| B. Upload in the request, PDF in the response | One synchronous endpoint | Simplest, but files pass through the API and a large file holds a request open |
| C. Gotenberg as a second service | API calls it over HTTP | Best isolation; a second service to deploy and watch, against the owner's preference for few |

The owner chose A. C stays possible later without the app noticing.

## Design

### Backend: a `conversions` module

A conversion is temporary. It is not a document: the PDF becomes a document only when the phone keeps it through `Library`, as every tool's result does. *(builder's call: this keeps one path for creating documents, works in workspaces that keep documents on the phone, and costs one extra upload of the PDF.)*

**Table `conversions`:** `id` (UUIDv7), `organization_id`, `user_id`, `file_name`, `mime_type`, `size_bytes`, `status` (`StrEnum`: `awaiting_upload`, `queued`, `converting`, `done`, `failed`), `error_code`, `input_key`, `output_key`, `output_size_bytes`, `expires_at`, timestamps.

**Endpoints** (organization-scoped, `ctx: OrgContext`, a conversion of another user or organization is a 404):

- `create_conversion` — `POST /organizations/{org}/conversions` with `file_name`, `mime_type`, `size_bytes`; reads `Idempotency-Key`. Returns the conversion and a presigned upload. Refused with:
  - `conversion.disabled` when the workspace has `office_convert` off;
  - `conversion.unsupported_type` for a type not in the list above;
  - `conversion.too_large` above `PRINTERHUB_MAX_CONVERT_SIZE_BYTES` (default 50 MB);
  - `conversion.storage_local_only` when the workspace keeps documents on devices only, or has `cloud_documents` off *(builder's call: that policy promises files stay on phones, and a conversion would break it)*;
  - `conversion.busy` when this person already has a conversion `queued` or `converting` *(builder's call: one at a time per person keeps the queue short)*.
- `start_conversion` — `POST .../conversions/{id}/start`. Checks the uploaded object exists and has the declared size (as `complete_upload` does), sets `queued`, enqueues the task with `tasks.enqueue`. Starting twice is harmless.
- `get_conversion` — `GET .../conversions/{id}`. Status, `error_code`, and once `done` a signed download link with its expiry.

Permission: the one that lets a member create documents.

**Worker task `convert_document(conversion_id)`** in `app/worker.py`:

- A module-level `asyncio.Semaphore(1)`: one LibreOffice at a time in the process. The conversion's time limit is applied with `asyncio.wait_for` around the subprocess only, after the semaphore is held, so waiting in line never times a conversion out. The arq timeout for this function is long (30 minutes) and only a backstop; a conversion it kills is marked `failed` by the cleanup cron (see below) *(builder's call)*.
- The subprocess gets a hard memory cap, `RLIMIT_AS` set in `preexec_fn` from `PRINTERHUB_CONVERT_MEMORY_BYTES` (default 1 GB). Hitting it ends as `conversion.unreadable` *(builder's call)*.
- Downloads the input to a temporary directory, runs
  `soffice --headless --norestore --nolockcheck -env:UserInstallation=file://<tmp>/profile --convert-to pdf --outdir <tmp>/out <tmp>/in/<name>`
  with `asyncio.create_subprocess_exec`, a fresh profile per run, its own process group, and `PRINTERHUB_CONVERT_TIMEOUT_SECONDS` (default 120); on timeout the group is killed.
- Success: uploads the PDF, `done`, `output_key` set, `expires_at` one hour on. Failure: `failed` with `conversion.timed_out`, `conversion.password_protected` (detected from LibreOffice's output where it can be), or `conversion.unreadable`. Not retried.
- The input object is deleted when the task ends, either way. The temporary directory always.
**Cleanup:** the existing purge cron also deletes conversions past `expires_at` and their objects. A conversion never started expires a day after it was made. A conversion still `queued` or `converting` 40 minutes after it was started is marked `failed` with `conversion.timed_out`, so a killed task never leaves someone `busy`.

**Storage adapter:** `ObjectStorage` gains `download_to(key, path)` and `upload_from(path, key, content_type)`, in the S3 implementation and the in-memory fake.

**Feature flag:** `office_convert` in `BUILT_IN_FLAGS`, on by default, "Convert Office files to PDF on the server."

**Settings:** `PRINTERHUB_MAX_CONVERT_SIZE_BYTES`, `PRINTERHUB_CONVERT_TIMEOUT_SECONDS`, `PRINTERHUB_CONVERT_MEMORY_BYTES`, `PRINTERHUB_SOFFICE_PATH` (default `soffice`), in `config.py` and `.env.example`.

**Dockerfile:** the runtime stage installs `libreoffice-writer-nogui libreoffice-calc-nogui libreoffice-impress-nogui` (or the non-`nogui` packages where those are missing) with `--no-install-recommends`, plus `fonts-dejavu`, `fonts-liberation2`, `fonts-crosextra-carlito`, `fonts-crosextra-caladea` so Word's Calibri and Cambria lay out at the same widths. `HOME` points somewhere writable for the `app` user.

**Tests:** through the HTTP API with the fakes. The task is tested with a stand-in converter (a function the worker calls, swapped in tests); one test marked `libreoffice` converts a real small `.docx` and skips when `soffice` is not installed. `make openapi` afterwards.

### App: one conversion, two ways in

**`ConversionsRepository`** in the repositories package: `convert(file) → Stream<ConversionProgress>` that creates, uploads with `FileTransfer`, starts, polls every 1.5 s, and downloads the PDF to a temporary file. Cancelling stops polling (the server's copy expires by itself). API failures become words in `error_messages.dart`.

**`PickedDocument.mimeType` is never null.** Known extensions map to their type (adding the Office ones and `text/plain`); anything else is `application/octet-stream`. `isOffice` says whether it can be converted. `PrintProblem.unsupportedFile` goes, and `IncomingCubit` stops dropping files.

**Accepting any file:** the document picker allows any file; `Info.plist` declares `public.data` for opening and sharing; `AndroidManifest.xml` takes `*/*` for `VIEW` and `SEND`. *(builder's call: the share sheet will now offer PrinterHub for every file; that is what "any document can be printed" means.)*

**Printing (`PrintCubit`):**

1. The printer lists the file's own type → sent untouched (unchanged for PDF and JPEG; now also for, say, `text/plain` on a printer that lists it).
2. An Office file, `office_convert` on, and the workspace may store files in the cloud → a new step, `converting`: "Making a PDF so any printer can print it…", with "Send as it is instead". When it is done the PDF is kept (`KeepFile`, source `converted_pdf`) and replaces the document on the screen, which goes on exactly as for a PDF (preview, page count, drawn as raster where the printer needs it).
3. Otherwise → "This printer may not print this kind of file", with **Send anyway**.

"Send as it is" and "Send anyway" send the file as `DirectFormat` with its own type if the printer lists it, else `application/octet-stream`. A printer that refuses (`client-error-document-format-not-supported` or a job that aborts) gives "The printer doesn't print .xyz files" from `print_words.dart`. A file sent as it is has no preview and no page count; options that need one (page range) are hidden for it.

Converting is not a job. The print job is recorded once the PDF is ready, as for any print, so `JobRecovery` needs nothing new; a failed or abandoned conversion leaves nothing in Activity *(builder's call)*.

**Asking once (the owner's decision).** The first time a phone is about to convert, on either way in, it stops and asks: the file is sent to the PrinterHub server to be made into a PDF and deleted within an hour; **Convert** or **Send as it is** (in the tool, **Cancel**). The answer "Convert" is remembered on the phone and not asked again; the other answers are not remembered. The privacy policy (`frontend/src/routes/privacy.tsx`) and the Play data-safety answers (`docs/play-store.md`) are updated in the same change, and must be live before the app version that converts is released.

`choosePrintFormat` gains the "send as it is" case; the decision of *whether* to is the person's and lives in `PrintCubit`. A test in `printer_protocols`, and the simulator gets a knob to list or not list `application/octet-stream` and to refuse a format, with a line in `docs/printer-compatibility.md`.

**The tool:** `ConvertCubit` (`ToolState`) and `ConvertPage` on `ToolScaffold`: "Choose a file", progress with Cancel, then `MadeFiles` and `RecentDocuments` with `made: converted_pdf`. A tile "To PDF — Word, Excel and PowerPoint as a PDF" in `toolTiles`, shown when `office_convert` and `cloud_documents` are on and the workspace does not keep documents on devices only.

**Only the PDF is kept.** The Office original is not kept in the Library; the phone always uploads it for conversion, even when the account already holds it *(builder's call: one path for every case)*.

**Opening an Office document:** `documentTools` offers "To PDF" for an Office file, opening the tool with the file in it.

**New source `converted_pdf`:** `DocumentSources`, backend `DocumentSource`, `DocumentWords.source`.

**Words:** every string in `app_en.arb`; conversion stages and failures in the tool's words file and `print_words.dart`.

## Left to the builder

- Package names on Debian trixie (the base of `python:3.14-slim`) and the resulting image size; record it in `docs/deployment.md`.
- How password protection shows in LibreOffice's output; if it cannot be told apart, `conversion.unreadable` covers it.
- Exact layout of the converting step on the print screen, within the existing components.
- Update `docs/feature-candidates.md`, `CLAUDE.md` (a line for the conversion and for printing any file), and the `mobile-ci.yml` matrix if a package is added.
- `make check`, `make app-check`, `make app-live-test` (the live test gains a conversion when `soffice` is present on the backend).
