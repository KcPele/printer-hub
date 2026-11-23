import uuid
from typing import Any

import httpx
import pytest
from sqlalchemy.ext.asyncio import AsyncSession

from app.adapters.storage.memory import MemoryStorage
from app.core.permissions import Role
from app.core.tasks import MemoryTaskQueue
from app.modules.conversions.models import Conversion, ConversionStatus
from app.modules.feature_flags import service as flags
from app.modules.feature_flags.schemas import FeatureFlagWrite
from tests.factories import member_headers
from tests.modules.test_jobs import Scene, key, make_scene

API = "/api/v1"
DOCX = "application/vnd.openxmlformats-officedocument.wordprocessingml.document"


def _url(scene: Scene) -> str:
    return f"{API}/organizations/{scene.organization.id}/conversions"


def _body(**overrides: Any) -> dict[str, Any]:
    body: dict[str, Any] = {"file_name": "Report.docx", "mime_type": DOCX, "size_bytes": 1234}
    body.update(overrides)
    return body


async def _scene(session: AsyncSession, **organization: Any) -> Scene:
    scene = await make_scene(session, **organization)
    await flags.seed_built_in_flags(session)
    return scene


async def _create(
    client: httpx.AsyncClient, scene: Scene, headers: dict[str, str] | None = None, **overrides: Any
) -> dict[str, Any]:
    response = await client.post(
        _url(scene), headers=headers or {**scene.headers, **key()}, json=_body(**overrides)
    )
    assert response.status_code == 201, response.text
    body: dict[str, Any] = response.json()
    return body


def _in_key(scene: Scene, conversion: dict[str, Any]) -> str:
    return f"organizations/{scene.organization.id}/conversions/{conversion['id']}/in"


async def test_create_returns_upload_and_awaits_it(
    client: httpx.AsyncClient, session: AsyncSession
) -> None:
    scene = await _scene(session)

    created = await _create(client, scene)

    assert created["status"] == "awaiting_upload"
    assert created["upload"]["url"]
    assert created["error_code"] is None


@pytest.mark.parametrize(
    ("overrides", "status", "code"),
    [
        ({"mime_type": "application/zip"}, 422, "conversion.unsupported_type"),
        ({"size_bytes": 52_428_801}, 422, "conversion.too_large"),
    ],
)
async def test_create_refuses_a_bad_file(
    client: httpx.AsyncClient,
    session: AsyncSession,
    overrides: dict[str, Any],
    status: int,
    code: str,
) -> None:
    scene = await _scene(session)

    response = await client.post(
        _url(scene), headers={**scene.headers, **key()}, json=_body(**overrides)
    )

    assert response.status_code == status
    assert response.json()["code"] == code


async def test_create_refuses_when_the_flag_is_off(
    client: httpx.AsyncClient, session: AsyncSession
) -> None:
    scene = await _scene(session)
    await flags.upsert(session, "office_convert", FeatureFlagWrite(enabled=False))

    response = await client.post(_url(scene), headers={**scene.headers, **key()}, json=_body())

    assert response.status_code == 403
    assert response.json()["code"] == "conversion.disabled"


async def test_create_refuses_when_documents_stay_on_devices(
    client: httpx.AsyncClient, session: AsyncSession
) -> None:
    scene = await _scene(session, settings={"document_storage_mode": "local_only"})

    response = await client.post(_url(scene), headers={**scene.headers, **key()}, json=_body())

    assert response.status_code == 403
    assert response.json()["code"] == "conversion.storage_local_only"


async def test_create_refuses_when_cloud_documents_is_off(
    client: httpx.AsyncClient, session: AsyncSession
) -> None:
    scene = await _scene(session)
    await flags.upsert(session, "cloud_documents", FeatureFlagWrite(enabled=False))

    response = await client.post(_url(scene), headers={**scene.headers, **key()}, json=_body())

    assert response.status_code == 403
    assert response.json()["code"] == "conversion.storage_local_only"


async def test_create_is_idempotent(client: httpx.AsyncClient, session: AsyncSession) -> None:
    scene = await _scene(session)
    headers = {**scene.headers, **key()}

    first = await client.post(_url(scene), headers=headers, json=_body())
    again = await client.post(_url(scene), headers=headers, json=_body())

    assert first.status_code == 201
    assert again.status_code == 200
    assert again.json()["id"] == first.json()["id"]


async def test_start_without_upload_is_conflict(
    client: httpx.AsyncClient, session: AsyncSession
) -> None:
    scene = await _scene(session)
    created = await _create(client, scene)

    response = await client.post(f"{_url(scene)}/{created['id']}/start", headers=scene.headers)

    assert response.status_code == 409
    assert response.json()["code"] == "conversion.upload_missing"


async def test_start_queues_once(
    client: httpx.AsyncClient,
    session: AsyncSession,
    storage: MemoryStorage,
    task_queue: MemoryTaskQueue,
) -> None:
    scene = await _scene(session)
    created = await _create(client, scene)
    storage.put_bytes(_in_key(scene, created), b"x" * 1234)

    first = await client.post(f"{_url(scene)}/{created['id']}/start", headers=scene.headers)
    second = await client.post(f"{_url(scene)}/{created['id']}/start", headers=scene.headers)

    assert first.status_code == second.status_code == 200
    assert first.json()["status"] == second.json()["status"] == "queued"
    queued = task_queue.named("convert_document")
    assert len(queued) == 1
    assert queued[0].kwargs == {"conversion_id": created["id"]}


async def test_second_active_conversion_is_busy(
    client: httpx.AsyncClient, session: AsyncSession, storage: MemoryStorage
) -> None:
    scene = await _scene(session)
    created = await _create(client, scene)
    storage.put_bytes(_in_key(scene, created), b"x" * 1234)
    await client.post(f"{_url(scene)}/{created['id']}/start", headers=scene.headers)

    response = await client.post(_url(scene), headers={**scene.headers, **key()}, json=_body())

    assert response.status_code == 409
    assert response.json()["code"] == "conversion.busy"


async def test_get_done_has_link(
    client: httpx.AsyncClient, session: AsyncSession, storage: MemoryStorage
) -> None:
    scene = await _scene(session)
    created = await _create(client, scene)
    url = f"{_url(scene)}/{created['id']}"

    waiting = await client.get(url, headers=scene.headers)
    conversion = await session.get(Conversion, uuid.UUID(created["id"]))
    assert conversion is not None
    conversion.status = ConversionStatus.DONE
    conversion.output_key = (
        f"organizations/{scene.organization.id}/conversions/{created['id']}/out.pdf"
    )
    await session.flush()
    done = await client.get(url, headers=scene.headers)

    assert waiting.json()["download_url"] is None
    assert waiting.json()["download_expires_at"] is None
    assert done.json()["status"] == "done"
    assert done.json()["download_url"]
    assert done.json()["download_expires_at"]


async def test_other_member_or_org_gets_404(
    client: httpx.AsyncClient, session: AsyncSession, storage: MemoryStorage
) -> None:
    scene = await _scene(session)
    created = await _create(client, scene)
    storage.put_bytes(_in_key(scene, created), b"x" * 1234)
    colleague = await member_headers(session, scene.organization, Role.ADMIN)
    stranger = await _scene(session)
    url = f"{_url(scene)}/{created['id']}"

    as_colleague = await client.get(url, headers=colleague)
    start_as_colleague = await client.post(f"{url}/start", headers=colleague)
    as_stranger = await client.get(f"{_url(stranger)}/{created['id']}", headers=stranger.headers)

    assert as_colleague.status_code == 404
    assert start_as_colleague.status_code == 404
    assert as_stranger.status_code == 404


async def test_feature_flags_report_office_convert_off_when_local_only(
    client: httpx.AsyncClient, session: AsyncSession
) -> None:
    cloud = await _scene(session)
    local = await _scene(session, settings={"document_storage_mode": "local_only"})

    on = await client.get(
        f"{API}/organizations/{cloud.organization.id}/feature-flags", headers=cloud.headers
    )
    off = await client.get(
        f"{API}/organizations/{local.organization.id}/feature-flags", headers=local.headers
    )

    assert on.json()["flags"]["office_convert"] is True
    assert off.json()["flags"]["office_convert"] is False


async def test_second_start_is_busy_while_another_is_active(
    client: httpx.AsyncClient, session: AsyncSession, storage: MemoryStorage
) -> None:
    scene = await _scene(session)
    first = await _create(client, scene)
    second = await _create(client, scene)
    storage.put_bytes(_in_key(scene, first), b"x" * 1234)
    storage.put_bytes(_in_key(scene, second), b"x" * 1234)

    started = await client.post(f"{_url(scene)}/{first['id']}/start", headers=scene.headers)
    refused = await client.post(f"{_url(scene)}/{second['id']}/start", headers=scene.headers)

    assert started.json()["status"] == "queued"
    assert refused.status_code == 409
    assert refused.json()["code"] == "conversion.busy"
