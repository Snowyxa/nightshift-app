"""Turns a file from the phone into something an AI can read. Only Python's own libraries."""

from __future__ import annotations

import re
import zipfile
from pathlib import Path
from xml.etree import ElementTree

IMAGES = {"image/jpeg", "image/png", "image/gif", "image/webp"}
MAX_TEXT = 400_000          # characters that go to an AI
MAX_UNPACKED = 60_000_000   # a small zip can unpack to something huge


class Unreadable(Exception):
    pass


def sniff(data: bytes, name: str) -> str:
    """The real kind of a file: image, pdf, office or text. What the phone calls it isn't trusted."""
    if data.startswith(b"\xff\xd8\xff"):
        return "image/jpeg"
    if data.startswith(b"\x89PNG\r\n\x1a\n"):
        return "image/png"
    if data[:6] in (b"GIF87a", b"GIF89a"):
        return "image/gif"
    if data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return "image/webp"
    if b"%PDF-" in data[:1024]:
        return "application/pdf"
    if data.startswith(b"PK\x03\x04"):
        suffix = Path(name).suffix.lower()
        if suffix in OFFICE:
            return "office" + suffix
        raise Unreadable("I can't read this kind of file yet.")
    if _decode(data) is not None:
        return "text/plain"
    raise Unreadable("I can't read this kind of file yet.")


def _decode(data: bytes) -> str | None:
    if data[:2] in (b"\xff\xfe", b"\xfe\xff"):
        return data.decode("utf-16", "replace")
    if b"\0" in data[:4096]:
        return None
    try:
        return data.decode("utf-8-sig")
    except UnicodeDecodeError:
        return data.decode("cp1252", "replace")


def text_of(path: Path, kind: str) -> str:
    """The words in a text or office file."""
    if kind == "text/plain":
        text = _decode(path.read_bytes()) or ""
    else:
        try:
            with zipfile.ZipFile(path) as archive:
                if sum(item.file_size for item in archive.infolist()) > MAX_UNPACKED:
                    raise Unreadable("This file is too big when it is unpacked.")
                text = OFFICE[kind.removeprefix("office")](archive)
        except (zipfile.BadZipFile, ElementTree.ParseError, KeyError, ValueError) as error:
            raise Unreadable("This file is damaged, I can't open it.") from error
    if len(text) > MAX_TEXT:
        text = text[:MAX_TEXT] + "\n\n[The rest of this file was too long and is left out.]"
    return text.strip()


def _xml(archive: zipfile.ZipFile, name: str) -> ElementTree.Element:
    data = archive.read(name)
    if b"<!DOCTYPE" in data or b"<!ENTITY" in data:     # never in a real office file
        raise ValueError("unexpected document type")
    return ElementTree.fromstring(data)


def _tag(element: ElementTree.Element) -> str:
    return element.tag.rpartition("}")[2]


def _paragraphs(root: ElementTree.Element) -> str:
    lines = []
    for paragraph in root.iter():
        if _tag(paragraph) == "p":
            parts = []
            for part in paragraph.iter():
                if _tag(part) == "t":
                    parts.append(part.text or "")
                elif _tag(part) in ("tab", "br"):
                    parts.append(" ")
            if parts:
                lines.append("".join(parts))
    return "\n".join(lines)


def _numbered(archive: zipfile.ZipFile, pattern: str) -> list[str]:
    found = [(int(m[1]), name) for name in archive.namelist() if (m := re.fullmatch(pattern, name))]
    return [name for _, name in sorted(found)]


def _word(archive: zipfile.ZipFile) -> str:
    return _paragraphs(_xml(archive, "word/document.xml"))


def _slides(archive: zipfile.ZipFile) -> str:
    names = _numbered(archive, r"ppt/slides/slide(\d+)\.xml")
    return "\n\n".join(f"Slide {n}\n{_paragraphs(_xml(archive, name))}" for n, name in enumerate(names, 1))


def _sheets(archive: zipfile.ZipFile) -> str:
    strings = []
    if "xl/sharedStrings.xml" in archive.namelist():
        strings = ["".join(t.text or "" for t in item.iter() if _tag(t) == "t")
                   for item in _xml(archive, "xl/sharedStrings.xml") if _tag(item) == "si"]
    names = [e.get("name", "") for e in _xml(archive, "xl/workbook.xml").iter() if _tag(e) == "sheet"]
    out = []
    for n, name in enumerate(_numbered(archive, r"xl/worksheets/sheet(\d+)\.xml")):
        rows = []
        for row in _xml(archive, name).iter():
            if _tag(row) != "row":
                continue
            cells: list[str] = []
            for cell in row:
                column = _column(cell.get("r", ""))
                cells += [""] * (min(column, 500) - len(cells))
                value = "".join(p.text or "" for p in cell.iter() if _tag(p) in ("v", "t"))
                if cell.get("t") == "s" and value:
                    value = strings[int(value)] if int(value) < len(strings) else ""
                cells.append(value)
            rows.append("\t".join(cells).rstrip())
        out.append(f"Sheet {names[n] if n < len(names) else n + 1}\n" + "\n".join(rows))
    return "\n\n".join(out)


def _column(reference: str) -> int:
    """B7 -> 1. Empty cells are left out of the file, so the place has to be counted."""
    number = 0
    for letter in re.match(r"[A-Z]*", reference)[0]:
        number = number * 26 + ord(letter) - 64
    return max(number - 1, 0)


OFFICE = {".docx": _word, ".pptx": _slides, ".xlsx": _sheets}
