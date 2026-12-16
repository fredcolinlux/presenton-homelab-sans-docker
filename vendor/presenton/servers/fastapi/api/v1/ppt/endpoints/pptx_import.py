"""Homelab: import a PPTX file as an editable Smart (HTML) presentation.

Uses the PPTX-to-HTML conversion already shipped with Presenton
(EXPORT_TASK_SERVICE.convert_pptx_to_html), then stores each slide as
html_content so the existing Smart editor and the local AI chat assistant
(Ollama) can edit it. No external service is contacted.
"""

from __future__ import annotations

import os
import re
import shutil
import uuid
from html.parser import HTMLParser
from typing import Any, Optional

from fastapi import APIRouter, Depends, File, Form, HTTPException, UploadFile
from pptx import Presentation as PptxPresentation
from sqlalchemy.ext.asyncio import AsyncSession

from constants.presentation import MAX_NUMBER_OF_SLIDES
from models.sql.presentation import PresentationModel, PresentationVersion
from models.sql.slide import SlideModel
from services.database import get_async_session
from services.export_task_service import EXPORT_TASK_SERVICE
from services.temp_file_service import TEMP_FILE_SERVICE
from utils.font_uploads import list_font_uploads
from utils.get_env import get_app_data_directory_env

PPTX_IMPORT_ROUTER = APIRouter(prefix="/pptx-import", tags=["PPTX import"])

EDITOR_WIDTH = 1280
EDITOR_HEIGHT = 720
MAX_UPLOAD_BYTES = 100 * 1024 * 1024

_STYLE_RE = re.compile(r"<style[^>]*>(.*?)</style>", re.I | re.S)
_BODY_RE = re.compile(r"<body[^>]*>(.*)</body>", re.I | re.S)
_SCRIPT_RE = re.compile(r"<script\b.*?<\/script>", re.I | re.S)
_ASSET_ATTR_RE = re.compile(
    r"""(\b(?:src|href|poster|xlink:href)\s*=\s*)(["'])(\./)?(images|fonts)/([^"']+)\2""",
    re.I,
)
_ASSET_CSS_RE = re.compile(
    r"""(url\(\s*)(["']?)(\./)?(images|fonts)/([^"')]+)\2(\s*\))""",
    re.I,
)
_DROP_SELECTORS = {"html", "body", "*", "*::before", "*::after", "html,body"}


class _TextExtractor(HTMLParser):
    def __init__(self) -> None:
        super().__init__()
        self.parts: list[str] = []
        self._skip = 0

    def handle_starttag(self, tag: str, attrs: Any) -> None:
        if tag in {"style", "script"}:
            self._skip += 1

    def handle_endtag(self, tag: str) -> None:
        if tag in {"style", "script"} and self._skip:
            self._skip -= 1

    def handle_data(self, data: str) -> None:
        if not self._skip and data.strip():
            self.parts.append(data.strip())


def html_to_text(markup: str) -> str:
    parser = _TextExtractor()
    try:
        parser.feed(markup)
    except Exception:
        return ""
    return " ".join(parser.parts)


_ZERO_WRAPPER_RE = re.compile(
    r"""<span style="display:block;width:100%;font-size:0">(.*?)</span>\s*</span>""",
    re.S,
)


def _fix_zero_font_sizes(body: str) -> str:
    def repl(m: re.Match[str]) -> str:
        inner = m.group(1)
        if "font-size" in inner:
            return m.group(0)
        text_len = len(html_to_text(inner))
        size = 44 if text_len <= 60 else 32
        return m.group(0).replace("font-size:0", f"font-size:{size}px", 1)

    return _ZERO_WRAPPER_RE.sub(repl, body)


def _scope_css(css: str, scope: str) -> str:
    """Prefix simple selectors with scope so slide CSS stays inside the slide."""
    css = re.sub(r"/\*.*?\*/", "", css, flags=re.S)
    dropped = {s.replace(" ", "") for s in _DROP_SELECTORS}
    out: list[str] = []
    for block in re.finditer(r"([^{}]+)\{([^{}]*)\}", css):
        kept = []
        for selector in (s.strip() for s in block.group(1).split(",")):
            if not selector or selector.startswith("@"):
                continue
            if selector.replace(" ", "") in dropped:
                continue
            kept.append(f"{scope} {selector}")
        if kept:
            out.append(", ".join(kept) + "{" + block.group(2).strip() + "}")
    return "\n".join(out)


def _app_data_url(fs_path: str) -> str:
    app_data = os.path.realpath(get_app_data_directory_env() or "")
    real = os.path.realpath(fs_path)
    rel = os.path.relpath(real, app_data)
    if rel.startswith(".."):
        raise HTTPException(status_code=500, detail="Conversion output outside app data")
    return "/app_data/" + rel.replace(os.sep, "/")


def build_slide_html(
    document: str,
    *,
    index: int,
    width: float,
    height: float,
    asset_base_url: str,
) -> str:
    styles = "\n".join(_STYLE_RE.findall(document))
    body_match = _BODY_RE.search(document)
    body = body_match.group(1) if body_match else _STYLE_RE.sub("", document)
    body = _SCRIPT_RE.sub("", body)
    # The converter writes font-size:0 on text wrappers and relies on the
    # inherited size; placeholders inheriting the theme size end up invisible.
    # Give those wrappers a readable default; runs with an explicit size keep it.
    body = _fix_zero_font_sizes(body)

    scope_class = f"pptx-import-{index}"
    scoped = _scope_css(styles, f".{scope_class}")

    def attr_repl(m: re.Match[str]) -> str:
        return f"{m.group(1)}{m.group(2)}{asset_base_url}/{m.group(4)}/{m.group(5)}{m.group(2)}"

    def css_repl(m: re.Match[str]) -> str:
        return f"{m.group(1)}{m.group(2)}{asset_base_url}/{m.group(4)}/{m.group(5)}{m.group(2)}{m.group(6)}"

    body = _ASSET_ATTR_RE.sub(attr_repl, body)
    body = _ASSET_CSS_RE.sub(css_repl, body)
    scoped = _ASSET_CSS_RE.sub(css_repl, scoped)

    width = float(width or EDITOR_WIDTH)
    height = float(height or EDITOR_HEIGHT)
    scale = min(EDITOR_WIDTH / width, EDITOR_HEIGHT / height)
    left = (EDITOR_WIDTH - width * scale) / 2
    top = (EDITOR_HEIGHT - height * scale) / 2
    transform = (
        "" if abs(scale - 1) < 1e-6 else f"transform:scale({scale:.6f});transform-origin:top left;"
    )

    return (
        f'<div class="{scope_class}" data-pptx-import="1" '
        f'style="position:relative;width:{EDITOR_WIDTH}px;height:{EDITOR_HEIGHT}px;'
        'overflow:hidden;background:#FFFFFF;font-family:Arial,Helvetica,sans-serif;">'
        + (f"<style>{scoped}</style>" if scoped else "")
        + f'<div style="position:absolute;left:{left:.2f}px;top:{top:.2f}px;'
        f'width:{width:.0f}px;height:{height:.0f}px;{transform}">'
        + body
        + "</div></div>"
    )


def _read_notes_and_titles(pptx_path: str) -> tuple[list[str], list[str]]:
    notes: list[str] = []
    titles: list[str] = []
    try:
        deck = PptxPresentation(pptx_path)
    except Exception:
        return notes, titles
    for slide in deck.slides:
        note = ""
        try:
            if slide.has_notes_slide and slide.notes_slide.notes_text_frame is not None:
                note = slide.notes_slide.notes_text_frame.text or ""
        except Exception:
            note = ""
        notes.append(note.strip())
        title = ""
        try:
            if slide.shapes.title is not None and slide.shapes.title.has_text_frame:
                title = (slide.shapes.title.text or "").strip()
        except Exception:
            title = ""
        titles.append(title)
    return notes, titles


async def _uploaded_font_map(used_fonts: list[str]) -> dict[str, str]:
    wanted = {f.strip().lower(): f.strip() for f in used_fonts if f and f.strip()}
    if not wanted:
        return {}
    result: dict[str, str] = {}
    try:
        uploads = await list_font_uploads()
    except Exception:
        return {}
    for info in uploads.fonts:
        for name in (info.family_name, info.normalized_family_name, info.full_name):
            key = (name or "").strip().lower()
            if key in wanted and wanted[key] not in result:
                # Keep URLs same-origin so they work behind nginx.
                result[wanted[key]] = re.sub(r"^https?://[^/]+", "", info.url)
    return result


@PPTX_IMPORT_ROUTER.post("/import")
async def import_pptx_as_presentation(
    pptx_file: UploadFile = File(..., description="PowerPoint file (.pptx)"),
    title: Optional[str] = Form(default=None),
    sql_session: AsyncSession = Depends(get_async_session),
):
    filename = pptx_file.filename or "presentation.pptx"
    if not filename.lower().endswith(".pptx"):
        raise HTTPException(status_code=400, detail="Only .pptx files are supported")

    temp_dir = TEMP_FILE_SERVICE.create_temp_dir(str(uuid.uuid4()))
    pptx_path = os.path.join(temp_dir, "source.pptx")
    size = 0
    with open(pptx_path, "wb") as out:
        while chunk := await pptx_file.read(1024 * 1024):
            size += len(chunk)
            if size > MAX_UPLOAD_BYTES:
                raise HTTPException(status_code=413, detail="File exceeds 100 MB")
            out.write(chunk)
    with open(pptx_path, "rb") as check:
        if check.read(2) != b"PK":
            raise HTTPException(status_code=400, detail="Invalid PPTX file")

    try:
        document = await EXPORT_TASK_SERVICE.convert_pptx_to_html(pptx_path, get_fonts=True)
    except HTTPException:
        raise
    except Exception as exc:
        raise HTTPException(status_code=500, detail=f"PPTX conversion failed: {exc}") from exc

    if not document.slides:
        raise HTTPException(status_code=400, detail="The PPTX file contains no slides")
    if len(document.slides) > MAX_NUMBER_OF_SLIDES:
        raise HTTPException(
            status_code=400,
            detail=f"Too many slides ({len(document.slides)}). Maximum is {MAX_NUMBER_OF_SLIDES}.",
        )

    artifact_dir = os.path.dirname(os.path.realpath(document.images_dir))
    asset_base_url = _app_data_url(artifact_dir)
    notes, titles = _read_notes_and_titles(pptx_path)
    used_fonts = [str(f) for f in (getattr(document, "fonts", None) or [])]
    font_map = await _uploaded_font_map(used_fonts)

    presentation_id = uuid.uuid4()
    stem = os.path.splitext(os.path.basename(filename))[0]
    deck_title = (title or "").strip() or (titles[0] if titles and titles[0] else stem)

    slides: list[SlideModel] = []
    for index, slide_document in enumerate(document.slides):
        slide_html = build_slide_html(
            slide_document,
            index=index,
            width=document.width,
            height=document.height,
            asset_base_url=asset_base_url,
        )
        slide_title = titles[index] if index < len(titles) and titles[index] else ""
        if not slide_title:
            slide_title = html_to_text(slide_document)[:80]
        slides.append(
            SlideModel(
                presentation=presentation_id,
                layout_group="smart-html",
                layout="smart-html",
                index=index,
                content={"title": slide_title},
                html_content=slide_html,
                speaker_note=notes[index] if index < len(notes) else "",
            )
        )

    presentation = PresentationModel(
        id=presentation_id,
        version=PresentationVersion.V2_STANDARD,
        content=f"Imported from {filename}",
        n_slides=len(slides),
        language="",
        title=deck_title,
        generation_mode="smart",
        fonts=font_map or None,
    )
    sql_session.add(presentation)
    sql_session.add_all(slides)
    await sql_session.commit()

    shutil.rmtree(temp_dir, ignore_errors=True)
    return {
        "id": str(presentation_id),
        "title": deck_title,
        "n_slides": len(slides),
        "source_width": document.width,
        "source_height": document.height,
        "fonts_used": used_fonts,
        "fonts_linked": sorted(font_map),
        "edit_path": f"/presentation?id={presentation_id}&type=smart",
    }
