"""Homelab: local gallery of designs and prompts.

Entries are snapshots of the user's own presentations (slides copied locally)
or prompts saved from them. Everything is stored in a local SQLite file under
APP_DATA_DIRECTORY/local-gallery/. No external service is contacted.
"""

from __future__ import annotations

import copy
import os
import sqlite3
import uuid
from datetime import UTC, datetime
from typing import Any, Literal, Optional

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from api.v1.auth.context import get_current_owner_id
from models.sql.presentation import PresentationModel, PresentationVersion
from models.sql.slide import SlideModel
from services.database import get_async_session
from utils.get_env import get_app_data_directory_env

LOCAL_GALLERY_ROUTER = APIRouter(prefix="/local-gallery", tags=["Local gallery"])

Kind = Literal["design", "prompt"]


def _db_path() -> str:
    app_data = get_app_data_directory_env()
    if not app_data:
        raise HTTPException(status_code=500, detail="APP_DATA_DIRECTORY is not set")
    owner = get_current_owner_id()
    base = os.path.join(app_data, "local-gallery")
    if owner is not None:
        base = os.path.join(base, "users", str(owner))
    os.makedirs(base, exist_ok=True)
    return os.path.join(base, "gallery.sqlite3")


def _connect() -> sqlite3.Connection:
    conn = sqlite3.connect(_db_path())
    conn.row_factory = sqlite3.Row
    conn.execute(
        """
        CREATE TABLE IF NOT EXISTS gallery_items (
            id TEXT PRIMARY KEY,
            kind TEXT NOT NULL,
            title TEXT NOT NULL,
            prompt TEXT NOT NULL DEFAULT '',
            description TEXT NOT NULL DEFAULT '',
            source_presentation_id TEXT,
            generation_mode TEXT NOT NULL DEFAULT 'standard',
            n_slides INTEGER NOT NULL DEFAULT 0,
            snapshot TEXT,
            created_at TEXT NOT NULL
        )
        """
    )
    return conn


def _row_to_public(row: sqlite3.Row, include_snapshot: bool = False) -> dict[str, Any]:
    import json

    item = {
        "id": row["id"],
        "kind": row["kind"],
        "title": row["title"],
        "prompt": row["prompt"],
        "description": row["description"],
        "source_presentation_id": row["source_presentation_id"],
        "generation_mode": row["generation_mode"],
        "n_slides": row["n_slides"],
        "created_at": row["created_at"],
    }
    if row["snapshot"]:
        snapshot = json.loads(row["snapshot"])
        slides = snapshot.get("slides") or []
        if slides:
            first = slides[0]
            item["preview"] = {
                "html_content": first.get("html_content"),
                "ui": first.get("ui"),
                "content": first.get("content"),
                "layout_group": first.get("layout_group"),
                "layout": first.get("layout"),
            }
        item["fonts"] = snapshot.get("fonts")
        if include_snapshot:
            item["snapshot"] = snapshot
    return item


class SaveFromPresentationRequest(BaseModel):
    presentation_id: uuid.UUID
    kind: Kind = "design"
    title: Optional[str] = Field(default=None, max_length=300)
    description: str = Field(default="", max_length=2000)
    prompt: Optional[str] = Field(default=None, max_length=20000)


class SavePromptRequest(BaseModel):
    title: str = Field(min_length=1, max_length=300)
    prompt: str = Field(min_length=1, max_length=20000)
    description: str = Field(default="", max_length=2000)


class UpdateItemRequest(BaseModel):
    title: Optional[str] = Field(default=None, max_length=300)
    prompt: Optional[str] = Field(default=None, max_length=20000)
    description: Optional[str] = Field(default=None, max_length=2000)


@LOCAL_GALLERY_ROUTER.get("/items")
async def list_gallery_items(kind: Optional[Kind] = None):
    with _connect() as conn:
        if kind:
            rows = conn.execute(
                "SELECT * FROM gallery_items WHERE kind = ? ORDER BY created_at DESC", (kind,)
            ).fetchall()
        else:
            rows = conn.execute(
                "SELECT * FROM gallery_items ORDER BY created_at DESC"
            ).fetchall()
    return [_row_to_public(row) for row in rows]


@LOCAL_GALLERY_ROUTER.get("/items/{item_id}")
async def get_gallery_item(item_id: str):
    with _connect() as conn:
        row = conn.execute("SELECT * FROM gallery_items WHERE id = ?", (item_id,)).fetchone()
    if row is None:
        raise HTTPException(status_code=404, detail="Gallery item not found")
    return _row_to_public(row, include_snapshot=True)


@LOCAL_GALLERY_ROUTER.post("/items/from-presentation")
async def save_from_presentation(
    body: SaveFromPresentationRequest,
    sql_session: AsyncSession = Depends(get_async_session),
):
    import json

    presentation = await sql_session.get(PresentationModel, body.presentation_id)
    if presentation is None:
        raise HTTPException(status_code=404, detail="Presentation not found")
    slides = (
        await sql_session.scalars(
            select(SlideModel)
            .where(SlideModel.presentation == presentation.id)
            .order_by(SlideModel.index)
        )
    ).all()

    snapshot = None
    if body.kind == "design":
        if not slides:
            raise HTTPException(status_code=400, detail="Presentation has no slides")
        snapshot = {
            "version": presentation.version.value
            if isinstance(presentation.version, PresentationVersion)
            else str(presentation.version),
            "content": presentation.content,
            "language": presentation.language,
            "title": presentation.title,
            "layout": copy.deepcopy(presentation.layout),
            "structure": copy.deepcopy(presentation.structure),
            "theme": copy.deepcopy(presentation.theme),
            "fonts": copy.deepcopy(presentation.fonts),
            "generation_mode": presentation.generation_mode,
            "slides": [
                {
                    "layout_group": s.layout_group,
                    "layout": s.layout,
                    "index": s.index,
                    "content": copy.deepcopy(s.content),
                    "html_content": s.html_content,
                    "speaker_note": s.speaker_note,
                    "properties": copy.deepcopy(s.properties),
                    "ui": copy.deepcopy(s.ui),
                }
                for s in slides
            ],
        }

    item_id = str(uuid.uuid4())
    title = (body.title or "").strip() or presentation.title or "Sans titre"
    prompt = body.prompt if body.prompt is not None else (presentation.content or "")
    if body.prompt is None and (not prompt.strip() or prompt.startswith("Imported from ")):
        # Imported decks have no prompt: use the slide text instead.
        from api.v1.ppt.endpoints.pptx_import import html_to_text

        chunks = []
        for s in slides:
            text = html_to_text(s.html_content or "") if s.html_content else ""
            if not text and isinstance(s.content, dict):
                text = " ".join(v for v in s.content.values() if isinstance(v, str))
            if text.strip():
                chunks.append(text.strip())
        if chunks:
            prompt = "\n".join(chunks)[:20000]
    with _connect() as conn:
        conn.execute(
            """INSERT INTO gallery_items
               (id, kind, title, prompt, description, source_presentation_id,
                generation_mode, n_slides, snapshot, created_at)
               VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)""",
            (
                item_id,
                body.kind,
                title,
                prompt or "",
                body.description,
                str(presentation.id),
                presentation.generation_mode or "standard",
                len(slides),
                json.dumps(snapshot) if snapshot is not None else None,
                datetime.now(UTC).isoformat(),
            ),
        )
        row = conn.execute("SELECT * FROM gallery_items WHERE id = ?", (item_id,)).fetchone()
    return _row_to_public(row)


@LOCAL_GALLERY_ROUTER.post("/items/prompt")
async def save_prompt(body: SavePromptRequest):
    item_id = str(uuid.uuid4())
    with _connect() as conn:
        conn.execute(
            """INSERT INTO gallery_items
               (id, kind, title, prompt, description, generation_mode, n_slides, created_at)
               VALUES (?, 'prompt', ?, ?, ?, 'standard', 0, ?)""",
            (item_id, body.title.strip(), body.prompt, body.description, datetime.now(UTC).isoformat()),
        )
        row = conn.execute("SELECT * FROM gallery_items WHERE id = ?", (item_id,)).fetchone()
    return _row_to_public(row)


@LOCAL_GALLERY_ROUTER.patch("/items/{item_id}")
async def update_gallery_item(item_id: str, body: UpdateItemRequest):
    updates = {k: v for k, v in body.model_dump().items() if v is not None}
    with _connect() as conn:
        row = conn.execute("SELECT * FROM gallery_items WHERE id = ?", (item_id,)).fetchone()
        if row is None:
            raise HTTPException(status_code=404, detail="Gallery item not found")
        if updates:
            assignments = ", ".join(f"{k} = ?" for k in updates)
            conn.execute(
                f"UPDATE gallery_items SET {assignments} WHERE id = ?",
                (*updates.values(), item_id),
            )
        row = conn.execute("SELECT * FROM gallery_items WHERE id = ?", (item_id,)).fetchone()
    return _row_to_public(row)


@LOCAL_GALLERY_ROUTER.delete("/items/{item_id}", status_code=204)
async def delete_gallery_item(item_id: str):
    with _connect() as conn:
        cur = conn.execute("DELETE FROM gallery_items WHERE id = ?", (item_id,))
        if cur.rowcount == 0:
            raise HTTPException(status_code=404, detail="Gallery item not found")
    return None


@LOCAL_GALLERY_ROUTER.post("/items/{item_id}/instantiate")
async def instantiate_design(
    item_id: str,
    sql_session: AsyncSession = Depends(get_async_session),
):
    """Create a new editable presentation from a saved design snapshot."""
    import json

    with _connect() as conn:
        row = conn.execute("SELECT * FROM gallery_items WHERE id = ?", (item_id,)).fetchone()
    if row is None:
        raise HTTPException(status_code=404, detail="Gallery item not found")
    if row["kind"] != "design" or not row["snapshot"]:
        raise HTTPException(status_code=400, detail="Only designs can be opened as a presentation")

    snapshot = json.loads(row["snapshot"])
    try:
        version = PresentationVersion(snapshot.get("version") or "v2-standard")
    except ValueError:
        version = PresentationVersion.V2_STANDARD
    slides_data = snapshot.get("slides") or []
    new_id = uuid.uuid4()
    mode = snapshot.get("generation_mode") or "standard"
    presentation = PresentationModel(
        id=new_id,
        version=version,
        content=snapshot.get("content") or "",
        n_slides=len(slides_data),
        language=snapshot.get("language") or "",
        title=f"{row['title']} (copie)",
        layout=copy.deepcopy(snapshot.get("layout")),
        structure=copy.deepcopy(snapshot.get("structure")),
        theme=copy.deepcopy(snapshot.get("theme")),
        fonts=copy.deepcopy(snapshot.get("fonts")),
        generation_mode="smart" if mode == "smart" else "standard",
    )
    sql_session.add(presentation)
    for index, s in enumerate(slides_data):
        sql_session.add(
            SlideModel(
                presentation=new_id,
                layout_group=s.get("layout_group") or "",
                layout=s.get("layout") or "",
                index=s.get("index", index),
                content=copy.deepcopy(s.get("content") or {}),
                html_content=s.get("html_content"),
                speaker_note=s.get("speaker_note"),
                properties=copy.deepcopy(s.get("properties")),
                ui=copy.deepcopy(s.get("ui")),
            )
        )
    await sql_session.commit()
    editor_type = "smart" if presentation.generation_mode == "smart" else "standard"
    return {
        "id": str(new_id),
        "edit_path": f"/presentation?id={new_id}&type={editor_type}",
    }
