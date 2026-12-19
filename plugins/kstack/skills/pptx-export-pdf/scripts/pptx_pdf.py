# /// script
# requires-python = ">=3.10"
# dependencies = [
#   "pymupdf>=1.24",
#   "pillow>=10",
#   "numpy>=1.26",
#   "img2pdf>=0.5",
#   "fonttools>=4.50",
#   "pywin32>=306; sys_platform == 'win32'",
# ]
# ///
"""pptx를 글자를 검색할 수 있는 고해상도 PDF로 내보낸다.

uv run pptx_pdf.py export  deck.pptx [-o deck.pdf]
uv run pptx_pdf.py inspect deck.pptx
uv run pptx_pdf.py verify  deck.pptx deck.pdf

슬라이드마다 세 방식 가운데 하나를 쓴다.
powerpoint: PowerPoint가 저장한 PDF 쪽을 그대로 쓴다.
overlay: SVG 그림을 숨기고 저장한 쪽 위에, 브라우저가 vector로 그린 SVG를 같은 자리에 얹는다.
raster: 고해상도 그림 한 장에 보이지 않는 글자 층을 얹는다.
"""
import argparse
import io
import json
import math
import os
import posixpath
import re
import shutil
import subprocess
import sys
import tempfile
import traceback
import unicodedata
import xml.etree.ElementTree as ET
import zipfile
from dataclasses import dataclass, field
from pathlib import Path

A = "http://schemas.openxmlformats.org/drawingml/2006/main"
P = "http://schemas.openxmlformats.org/presentationml/2006/main"
R = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
ASVG = "http://schemas.microsoft.com/office/drawing/2016/SVG/main"
IMAGE_REL = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/image"
SVG_EXT = re.compile(r'<a:ext uri="\{96DAC541-7B7A-43D3-8B79-37D633B846F1\}">.*?</a:ext>', re.S)
PIC = re.compile(r"<p:pic\b[^>]*>.*?</p:pic>", re.S)
EMU = 12700.0

MSO_GROUP, MSO_PLACEHOLDER = 6, 14
TEXT_ONLY_TYPES = {1, 5, 14, 17}
GENERIC_FAMILIES = {"serif", "sans-serif", "monospace", "cursive", "fantasy", "system-ui", "ui-sans-serif", "ui-serif", "ui-monospace", "inherit", "initial"}

MIN_TEXT = 0.97
MAX_BLOCK = 0.12
MAX_MEAN = 0.02
MIN_IMAGE_DPI = 150


class Fail(Exception):
    pass


def release_frames(error):
    """예외와 그 원인의 traceback이 붙든 지역 변수를 놓는다.

    PyMuPDF 안에서 난 예외의 frame은 문서를 붙들고 있어, 문서를 닫아도 임시 폴더의 파일이 잠긴 채로 남는다.
    PowerPoint도 COM 참조가 남아 있는 동안에는 종료하지 않는다.
    """
    seen = set()
    while error is not None and id(error) not in seen:
        seen.add(id(error))
        traceback.clear_frames(error.__traceback__)
        error = error.__cause__ or error.__context__


class Parser(argparse.ArgumentParser):
    """잘못된 인자를 종료 코드 1로 끝낸다. 2는 CHECK가 붙은 쪽이 있다는 뜻으로만 쓴다."""

    def error(self, message):
        self.print_usage(sys.stderr)
        print(f"error: {message}", file=sys.stderr)
        sys.exit(1)


def norm(text):
    text = unicodedata.normalize("NFKC", text)
    return "".join(ch for ch in text if not ch.isspace() and unicodedata.category(ch)[0] != "C")


def tokens(text):
    return [t for t in (norm(part) for part in re.split(r"\s+", text)) if t]


def coverage(expected, found):
    total = sum(len(t) for t in expected)
    if not total:
        return 1.0
    return sum(len(t) for t in expected if t in found) / total


@dataclass
class SvgPicture:
    part: str
    shape_id: int
    svg: bytes
    crop: tuple
    reasons: list
    frame: tuple | None
    text: str
    has_text: bool
    hidden: bool = False
    job: int = -1

    def full_size(self, w, h):
        left, top, right, bottom = self.crop
        return w / max(1e-6, 1 - left - right), h / max(1e-6, 1 - top - bottom)

    def clip(self, w, h):
        full_w, full_h = self.full_size(w, h)
        x, y = self.crop[0] * full_w, self.crop[1] * full_h
        return (x, y, x + w, y + h)


@dataclass
class Shape:
    id: int
    type: int
    name: str
    rect: tuple
    rotation: float
    z: int
    visible: bool
    paints: bool
    text: str = ""
    in_group: bool = False
    ref: object = None

    def bbox(self):
        x0, y0, x1, y1 = self.rect
        if abs(self.rotation) < 0.01:
            return self.rect
        cx, cy, t = (x0 + x1) / 2, (y0 + y1) / 2, math.radians(self.rotation)
        pts = [((x - cx) * math.cos(t) - (y - cy) * math.sin(t) + cx, (x - cx) * math.sin(t) + (y - cy) * math.cos(t) + cy) for x, y in ((x0, y0), (x1, y0), (x1, y1), (x0, y1))]
        return (min(p[0] for p in pts), min(p[1] for p in pts), max(p[0] for p in pts), max(p[1] for p in pts))


@dataclass
class Slide:
    index: int
    part: str
    hidden: bool
    shapes: list = field(default_factory=list)
    svgs: list = field(default_factory=list)
    layout_svgs: list = field(default_factory=list)
    method: str = "powerpoint"
    notes: list = field(default_factory=list)
    page: int = -1
    ref: object = None


def read_rels(z, part):
    folder, name = posixpath.split(part)
    rels = f"{folder}/_rels/{name}.rels"
    out = {}
    if rels not in z.namelist():
        return out
    for rel in ET.fromstring(z.read(rels)):
        if rel.get("TargetMode") == "External":
            continue
        target = rel.get("Target")
        out[rel.get("Id")] = (rel.get("Type"), target.lstrip("/") if target.startswith("/") else posixpath.normpath(posixpath.join(folder, target)))
    return out


def slide_parts(z):
    rels = read_rels(z, "ppt/presentation.xml")
    root = ET.fromstring(z.read("ppt/presentation.xml"))
    ids = root.find(f"{{{P}}}sldIdLst")
    return [rels[item.get(f"{{{R}}}id")][1] for item in (ids if ids is not None else [])]


def slide_size(z):
    size = ET.fromstring(z.read("ppt/presentation.xml")).find(f"{{{P}}}sldSz")
    return int(size.get("cx")) / EMU, int(size.get("cy")) / EMU


def svg_text(svg):
    try:
        root = ET.fromstring(svg)
    except ET.ParseError:
        return "", True
    parts = [" ".join(el.itertext()) for el in root.iter() if el.tag.rsplit("}", 1)[-1] == "text"]
    text = " ".join(parts)
    return text, bool(norm(text))


def hidden_ids(root):
    """숨긴 도형과 숨긴 group에 든 도형의 id.

    PowerPoint는 group의 Visible을 그 안의 도형에 반영하지 않고, group 안의 group은 COM으로 돌려주지 않는다.
    """
    out = set()

    def walk(node, hidden):
        for child in node:
            props = child.find(f"*/{{{P}}}cNvPr")
            if props is None:
                walk(child, hidden)
                continue
            gone = hidden or props.get("hidden") in ("1", "true")
            if gone:
                out.add(int(props.get("id")))
            if child.tag == f"{{{P}}}grpSp":
                walk(child, gone)

    tree = root.find(f"{{{P}}}cSld/{{{P}}}spTree")
    if tree is not None:
        walk(tree, False)
    return out


def svg_pictures(z, part):
    root = ET.fromstring(z.read(part))
    rels = read_rels(z, part)
    gone = hidden_ids(root)
    grouped = {id(pic) for grp in root.iter(f"{{{P}}}grpSp") for pic in grp.iter(f"{{{P}}}pic")}
    out = []
    for pic in root.iter(f"{{{P}}}pic"):
        blip = pic.find(f"{{{P}}}blipFill/{{{A}}}blip")
        svg_blip = blip.find(f".//{{{ASVG}}}svgBlip") if blip is not None else None
        target = rels.get(svg_blip.get(f"{{{R}}}embed")) if svg_blip is not None else None
        if target is None or target[1] not in z.namelist():
            continue
        reasons = []
        src = pic.find(f"{{{P}}}blipFill/{{{A}}}srcRect")
        crop = tuple(int(src.get(k, 0)) / 100000 for k in "ltrb") if src is not None else (0.0, 0.0, 0.0, 0.0)
        if min(crop) < 0:
            reasons.append("svg picture is padded inside its frame")
        if any(child.tag != f"{{{A}}}extLst" for child in blip):
            reasons.append("svg picture is recolored or transparent")
        props = pic.find(f"{{{P}}}spPr")
        frame = None
        if props is not None:
            xfrm = props.find(f"{{{A}}}xfrm")
            if xfrm is not None:
                if xfrm.get("flipH") in ("1", "true") or xfrm.get("flipV") in ("1", "true"):
                    reasons.append("svg picture is flipped")
                off, ext = xfrm.find(f"{{{A}}}off"), xfrm.find(f"{{{A}}}ext")
                if off is not None and ext is not None and id(pic) not in grouped and not int(xfrm.get("rot", 0)):
                    x, y, w, h = int(off.get("x")) / EMU, int(off.get("y")) / EMU, int(ext.get("cx")) / EMU, int(ext.get("cy")) / EMU
                    frame = (x, y, x + w, y + h)
            geom = props.find(f"{{{A}}}prstGeom")
            if geom is not None and geom.get("prst") != "rect":
                reasons.append("svg picture is masked by a shape")
            line = props.find(f"{{{A}}}ln")
            if line is not None and len(line) and line.find(f"{{{A}}}noFill") is None:
                reasons.append("svg picture has an outline")
            effects = props.find(f"{{{A}}}effectLst")
            if (effects is not None and len(effects)) or props.find(f"{{{A}}}scene3d") is not None:
                reasons.append("svg picture has an effect")
        svg = z.read(target[1])
        text, has_text = svg_text(svg)
        shape_id = int(pic.find(f"{{{P}}}nvPicPr/{{{P}}}cNvPr").get("id"))
        out.append(SvgPicture(part, shape_id, svg, crop, reasons, frame, text, has_text, shape_id in gone))
    return out


def layout_chain(z, slide_part):
    chain = []
    part = slide_part
    for kind in ("slideLayout", "slideMaster"):
        nxt = [target for rel_type, target in read_rels(z, part).values() if rel_type.endswith("/" + kind)]
        if not nxt:
            break
        part = nxt[0]
        chain.append(part)
    return chain


def inherited_svgs(z, parts):
    """슬라이드 part마다 layout과 master에서 물려받아 그 슬라이드에 보이는 SVG 그림.

    슬라이드의 showMasterSp가 꺼져 있으면 layout과 master의 도형이, layout의 showMasterSp가 꺼져 있으면 master의 도형이 보이지 않는다.
    """
    pics, shows = {}, {}

    def shows_parent(part):
        if part not in shows:
            shows[part] = ET.fromstring(z.read(part)).get("showMasterSp") not in ("0", "false")
        return shows[part]

    out = {}
    for part in parts:
        out[part], child = [], part
        for parent in layout_chain(z, part):
            if not shows_parent(child):
                break
            if parent not in pics:
                pics[parent] = [pic for pic in svg_pictures(z, parent) if not pic.hidden]
            out[part] += pics[parent]
            child = parent
    return out


def read_parts(z):
    """슬라이드 part의 목록과, part마다 SVG 그림, 숨긴 도형의 id, 물려받은 SVG 그림."""
    parts = slide_parts(z)
    svgs = {part: svg_pictures(z, part) for part in parts}
    hidden = {part: hidden_ids(ET.fromstring(z.read(part))) for part in parts}
    return parts, svgs, hidden, inherited_svgs(z, parts)


def core_title(z):
    try:
        root = ET.fromstring(z.read("docProps/core.xml"))
    except (KeyError, ET.ParseError):
        return ""
    node = root.find("{http://purl.org/dc/elements/1.1/}title")
    return (node.text or "").strip() if node is not None else ""


def used_fonts(z):
    fonts = {}

    def add(name, where):
        name = name.strip().strip("'\"")
        if name and not name.startswith("+") and name.lower() not in GENERIC_FAMILIES:
            fonts.setdefault(name, set()).add(where)

    for name in z.namelist():
        if re.fullmatch(r"ppt/theme/theme\d+\.xml", name):
            xml = z.read(name).decode("utf-8", "replace")
            for block in re.findall(r"<a:(?:major|minor)Font>.*?</a:(?:major|minor)Font>", xml, re.S):
                for tag in ("latin", "ea"):
                    for face in re.findall(rf'<a:{tag} typeface="([^"]*)"', block):
                        add(face, "theme")
        elif re.fullmatch(r"ppt/(slides|slideLayouts|slideMasters)/[^/]+\.xml", name):
            for face in re.findall(r'<a:(?:latin|ea|cs|sym) typeface="([^"]*)"', z.read(name).decode("utf-8", "replace")):
                add(face, "text")
        elif name.endswith(".svg"):
            svg = z.read(name).decode("utf-8", "replace")
            for families in re.findall(r'font-family\s*[:=]\s*"([^"]+)"', svg) + re.findall(r"font-family\s*:\s*([^;\"}]+)", svg):
                first = families.replace("&quot;", '"').split(",")[0]
                add(first, "svg")
    return fonts


def installed_fonts():
    from fontTools.ttLib import TTFont, TTLibError

    files = set()
    if sys.platform == "win32":
        import winreg

        roots = [(winreg.HKEY_LOCAL_MACHINE, os.path.join(os.environ.get("WINDIR", r"C:\Windows"), "Fonts")), (winreg.HKEY_CURRENT_USER, "")]
        for hive, base in roots:
            try:
                key = winreg.OpenKey(hive, r"SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts")
            except OSError:
                continue
            for i in range(winreg.QueryInfoKey(key)[1]):
                value = winreg.EnumValue(key, i)[1]
                if isinstance(value, str):
                    files.add(value if os.path.isabs(value) else os.path.join(base, value))
    index = {}
    for path in files:
        if not path.lower().endswith((".ttf", ".otf", ".ttc")) or not os.path.exists(path):
            continue
        for number in range(64):
            try:
                font = TTFont(path, fontNumber=number, lazy=True)
            except (TTLibError, OSError, ValueError, AssertionError):
                break
            try:
                kind = "cff" if font.sfntVersion == "OTTO" else "truetype"
                restricted = "OS/2" in font and bool(font["OS/2"].fsType & 0x0002)
                for record in font["name"].names:
                    if record.nameID in (1, 16):
                        try:
                            index.setdefault(record.toUnicode().strip().lower(), {"kind": kind, "restricted": restricted, "file": path})
                        except UnicodeDecodeError:
                            pass
            except Exception:
                pass
            finally:
                font.close()
            if not path.lower().endswith(".ttc"):
                break
    return index


def font_report(z):
    index = installed_fonts()
    rows = []
    for name, where in sorted(used_fonts(z).items()):
        hit = index.get(name.lower())
        if hit is None:
            status, effect = "missing", "PowerPoint and the browser each substitute another font"
        elif hit["restricted"]:
            status, effect = "restricted", "PowerPoint draws its glyphs as outlines and adds hidden text"
        elif hit["kind"] == "cff":
            status, effect = "cff", "PowerPoint draws its glyphs as outlines and adds hidden text"
        else:
            status, effect = "truetype", "embedded as text"
        rows.append({"font": name, "used_in": sorted(where), "status": status, "effect": effect})
    return rows


class PowerPoint:
    def __enter__(self):
        if sys.platform != "win32":
            raise Fail("PowerPoint automation needs Windows with Microsoft PowerPoint installed")
        import pythoncom
        import win32com.client

        pythoncom.CoInitialize()
        try:
            self.app = win32com.client.DispatchEx("PowerPoint.Application")
        except Exception as error:
            raise Fail(f"cannot start PowerPoint: {error}") from error
        self.keep = bool(self.app.Visible) or self.app.Presentations.Count > 0
        self.open_decks = []
        self.saved = {}
        for name, value in (("DisplayAlerts", 1), ("AutomationSecurity", 3)):
            try:
                self.saved[name] = getattr(self.app, name)
                setattr(self.app, name, value)
            except Exception:
                pass
        return self

    def open(self, path):
        deck = self.app.Presentations.Open(str(path), True, False, False)
        self.open_decks.append(deck)
        return deck

    def __exit__(self, *exc):
        for deck in self.open_decks:
            try:
                deck.Close()
            except Exception:
                pass
        for name, value in self.saved.items():
            try:
                setattr(self.app, name, value)
            except Exception:
                pass
        try:
            if not self.keep and self.app.Presentations.Count == 0:
                self.app.Quit()
        except Exception:
            pass
        return False


def shape_text(sh):
    parts = []
    try:
        if sh.HasTextFrame and sh.TextFrame2.HasText:
            parts.append(sh.TextFrame2.TextRange.Text)
    except Exception:
        pass
    try:
        if sh.HasTable:
            table = sh.Table
            for r in range(1, table.Rows.Count + 1):
                for c in range(1, table.Columns.Count + 1):
                    frame = table.Cell(r, c).Shape.TextFrame2
                    if frame.HasText:
                        parts.append(frame.TextRange.Text)
    except Exception:
        pass
    return "\n".join(parts)


def read_shapes(collection, out, in_group=False):
    for sh in collection:
        try:
            kind = int(sh.Type)
            rect = (sh.Left, sh.Top, sh.Left + sh.Width, sh.Top + sh.Height)
            rotation = float(sh.Rotation)
            if kind == MSO_GROUP:
                read_shapes(sh.GroupItems, out, True)
                continue
            text = shape_text(sh)
            paints = True
            if kind in TEXT_ONLY_TYPES:
                paints = bool(norm(text)) or bool(sh.Fill.Visible) or bool(sh.Line.Visible)
            if kind == MSO_PLACEHOLDER and int(sh.PlaceholderFormat.ContainedType) not in TEXT_ONLY_TYPES:
                paints = True
            out.append(Shape(int(sh.Id), kind, sh.Name, rect, rotation, int(sh.ZOrderPosition), bool(sh.Visible), paints, text, in_group, sh))
        except Exception:
            out.append(Shape(-1, -1, "?", (0, 0, 1e6, 1e6), 0.0, 1 << 30, True, True))


def read_slides(pres, parts, svgs, hidden, inherited):
    if pres.Slides.Count != len(parts):
        raise Fail("PowerPoint and the file disagree on the number of slides")
    slides = []
    for sl, part in zip(pres.Slides, parts):
        slide = Slide(int(sl.SlideIndex), part, bool(sl.SlideShowTransition.Hidden), ref=sl)
        read_shapes(sl.Shapes, slide.shapes)
        for shape in slide.shapes:
            shape.visible = shape.visible and shape.id not in hidden[part]
        slide.svgs = svgs[part]
        slide.layout_svgs = inherited[part]
        slides.append(slide)
    return slides


def shape_lines(sh):
    lines = []

    def frame_lines(frame):
        if not frame.HasText:
            return
        ranges = frame.TextRange.Lines
        for i in range(1, ranges.Count + 1):
            line = ranges.Item(i)
            text = line.Text.replace("\r", " ").replace("\x0b", " ").strip()
            if norm(text) and line.BoundWidth > 0 and line.BoundHeight > 0:
                lines.append((text, (line.BoundLeft, line.BoundTop, line.BoundLeft + line.BoundWidth, line.BoundTop + line.BoundHeight)))

    try:
        if sh.HasTextFrame:
            frame_lines(sh.TextFrame2)
    except Exception:
        pass
    try:
        if sh.HasTable:
            table = sh.Table
            for r in range(1, table.Rows.Count + 1):
                for c in range(1, table.Columns.Count + 1):
                    frame_lines(table.Cell(r, c).Shape.TextFrame2)
    except Exception:
        pass
    return lines


def overlap(a, b):
    return max(0.0, min(a[2], b[2]) - max(a[0], b[0])) * max(0.0, min(a[3], b[3]) - max(a[1], b[1]))


def plan(slide, size):
    by_id = {}
    for shape in slide.shapes:
        by_id.setdefault(shape.id, shape)
    svg_ids = {pic.shape_id for pic in slide.svgs}
    page = (0.0, 0.0, size[0], size[1])
    reasons = []
    for pic in slide.svgs:
        shape = by_id.get(pic.shape_id)
        if shape is None:
            reasons.append("svg picture not found through PowerPoint")
            continue
        if sum(1 for other in slide.shapes if other.id == pic.shape_id) > 1:
            reasons.append("two shapes share the id of an svg picture")
        if not shape.visible or not overlap(shape.rect, page):
            continue
        reasons.extend(pic.reasons)
        if abs(shape.rotation) > 0.01:
            reasons.append("svg picture is rotated")
        for other in slide.shapes:
            if other.z > shape.z and other.visible and other.paints and other.id not in svg_ids and overlap(other.bbox(), shape.rect) > 1.0:
                reasons.append(f"'{other.name}' lies on top of an svg picture")
                break
    if reasons:
        return "raster", sorted(set(reasons))
    visible = [pic for pic in slide.svgs if by_id[pic.shape_id].visible and overlap(by_id[pic.shape_id].rect, page)]
    return ("overlay" if visible else "powerpoint"), []


def find_browser(explicit):
    candidates = [explicit, os.environ.get("PPTX_PDF_BROWSER")]
    if sys.platform == "win32":
        import winreg

        for exe in ("chrome.exe", "msedge.exe"):
            for hive in (winreg.HKEY_CURRENT_USER, winreg.HKEY_LOCAL_MACHINE):
                try:
                    candidates.append(winreg.QueryValue(hive, rf"SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\{exe}"))
                except OSError:
                    pass
        for base in (os.environ.get("PROGRAMFILES"), os.environ.get("PROGRAMFILES(X86)"), os.environ.get("LOCALAPPDATA")):
            if base:
                candidates.append(os.path.join(base, "Google", "Chrome", "Application", "chrome.exe"))
                candidates.append(os.path.join(base, "Microsoft", "Edge", "Application", "msedge.exe"))
    else:
        candidates += [shutil.which(name) for name in ("google-chrome", "chromium", "chromium-browser", "microsoft-edge")]
    for path in candidates:
        if path and os.path.exists(path):
            return path
    return None


SVG_ROOT = re.compile(r"<svg\b[^>]*>")
SVG_UNITS = {"": 1.0, "px": 1.0, "pt": 96 / 72, "pc": 16.0, "mm": 96 / 25.4, "cm": 96 / 2.54, "in": 96.0}


def fit_svg(data):
    """SVG의 root가 자기를 담은 틀을 가득 채우게 한다. PowerPoint가 그림을 틀에 맞춰 늘리는 것과 같게 한다."""
    head = data[:200].decode("ascii", "replace")
    declared = re.search(r'<\?xml[^>]*encoding\s*=\s*["\']([\w.-]+)', head)
    try:
        text = data.decode(declared.group(1) if declared else "utf-8-sig")
    except (LookupError, UnicodeDecodeError):
        text = data.decode("utf-8", "replace")
    text = re.sub(r'(<\?xml[^>]*encoding\s*=\s*["\'])[\w.-]+', r"\g<1>UTF-8", text, count=1)
    root = SVG_ROOT.search(text)
    if root is None:
        return text
    tag = root.group(0)
    size = {}
    for name in ("width", "height"):
        found = re.search(rf'\s{name}\s*=\s*["\']\s*([\d.]+)\s*([a-z]*)\s*["\']', tag)
        if found and found.group(2) in SVG_UNITS:
            size[name] = float(found.group(1)) * SVG_UNITS[found.group(2)]
    end = "/>" if tag.endswith("/>") else ">"
    body = re.sub(r'\s(?:width|height|preserveAspectRatio)\s*=\s*(?:"[^"]*"|\'[^\']*\')', "", tag[: -len(end)])
    body = re.sub(r'(\sstyle\s*=\s*["\'][^"\']*?)\b(?:width|height)\s*:[^;"\']*;?', r"\1", body)
    body = re.sub(r'(\sstyle\s*=\s*["\'][^"\']*?)\b(?:width|height)\s*:[^;"\']*;?', r"\1", body)
    if "viewBox" not in body and len(size) == 2:
        body += f' viewBox="0 0 {size["width"]:g} {size["height"]:g}"'
    return text[: root.start()] + body + ' width="100%" height="100%" preserveAspectRatio="none"' + end + text[root.end() :]


def print_svgs(jobs, work, browser):
    """jobs: (svg bytes, 너비 pt, 높이 pt). 쪽마다 SVG 하나를 왼쪽 위에 놓은 PDF를 만든다.

    SVG는 iframe 안의 문서로 넣는다. img로 넣으면 글꼴의 대체 글리프가 다른 글자로 추출되고,
    한 문서에 inline으로 모으면 SVG끼리 id와 CSS class가 겹친다.
    문서로 열린 SVG는 script를 실행하고 외부 주소를 부르므로 sandbox로 script를, 죽은 proxy로 네트워크를 막는다.
    sandbox iframe을 프로세스로 격리하면 iframe마다 글꼴이 따로 들어가 PDF가 몇 배로 커지므로 격리는 끈다.
    """
    width = max(job[1] for job in jobs) + 2
    height = max(job[2] for job in jobs) + 2
    folder = work / "svg"
    folder.mkdir(exist_ok=True)
    sections = []
    for i, (svg, w, h) in enumerate(jobs):
        (folder / f"{i}.svg").write_text(fit_svg(svg), encoding="utf-8")
        sections.append(f'<section><iframe sandbox="" src="{i}.svg" style="width:{w:.3f}pt;height:{h:.3f}pt"></iframe></section>')
    html = (
        '<!DOCTYPE html><html><head><meta charset="utf-8"><style>'
        f"@page{{size:{width:.3f}pt {height:.3f}pt;margin:0}}html,body{{margin:0;padding:0;background:transparent}}"
        f"section{{position:relative;width:{width:.3f}pt;height:{height:.3f}pt;overflow:hidden;break-after:page}}"
        "section:last-child{break-after:auto}iframe{position:absolute;left:0;top:0;border:0;display:block;background:transparent}"
        f"</style></head><body>{''.join(sections)}</body></html>"
    )
    page, pdf, profile = folder / "index.html", work / "svgs.pdf", work / "browser-profile"
    page.write_text(html, encoding="utf-8")
    contained = ["--proxy-server=http://127.0.0.1:9", "--proxy-bypass-list=<-loopback>", "--host-resolver-rules=MAP * ~NOTFOUND", "--disable-features=IsolateSandboxedIframes"]
    command = [browser, "--headless=new", "--disable-gpu", "--no-first-run", "--disable-extensions", *contained, f"--user-data-dir={profile}", "--no-pdf-header-footer", f"--print-to-pdf={pdf}", page.as_uri()]
    try:
        subprocess.run(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=120 + 2 * len(jobs))
    except subprocess.TimeoutExpired as error:
        raise Fail("the browser did not finish printing the svg pictures") from error
    if not pdf.exists():
        raise Fail(f"the browser wrote no PDF: {browser}")
    return pdf


def patch_deck(src, dst, renders):
    """renders: part -> {shape id: png bytes}. SVG 참조를 떼고 고해상도 PNG를 가리키게 한 사본을 만든다."""
    count = 0
    with zipfile.ZipFile(src) as zin, zipfile.ZipFile(dst, "w", zipfile.ZIP_DEFLATED) as zout:
        added, extra_rels, patched = {}, {}, {}
        for part, images in renders.items():
            xml = zin.read(part).decode("utf-8")
            folder, name = posixpath.split(part)
            rels_name = f"{folder}/_rels/{name}.rels"

            def fix(match):
                nonlocal count
                block = match.group(0)
                found = re.search(r'<p:cNvPr\b[^>]*?\bid="(\d+)"', block)
                if not found or int(found.group(1)) not in images:
                    return block
                count += 1
                media = f"ppt/media/pxp{count}.png"
                rid = f"rIdPxp{count}"
                added[media] = images[int(found.group(1))]
                extra_rels.setdefault(rels_name, []).append(f'<Relationship Id="{rid}" Type="{IMAGE_REL}" Target="../media/pxp{count}.png"/>')
                block = re.sub(r"<a:extLst>\s*</a:extLst>", "", SVG_EXT.sub("", block))
                block, n = re.subn(r'(<a:blip\b[^>]*?\br:embed=")[^"]*"', rf'\g<1>{rid}"', block, count=1)
                if not n:
                    block = block.replace("<a:blip", f'<a:blip r:embed="{rid}"', 1)
                return block

            patched[part] = PIC.sub(fix, xml)
        for item in zin.infolist():
            data = zin.read(item.filename)
            if item.filename in patched:
                data = patched[item.filename].encode("utf-8")
            elif item.filename in extra_rels:
                data = data.decode("utf-8").replace("</Relationships>", "".join(extra_rels[item.filename]) + "</Relationships>").encode("utf-8")
            elif item.filename == "[Content_Types].xml" and b'Extension="png"' not in data:
                data = data.replace(b"<Default ", b'<Default Extension="png" ContentType="image/png"/><Default ', 1)
            zout.writestr(item, data)
        for media, data in added.items():
            zout.writestr(media, data)
    return count


def visual_diff(a, b, masks=()):
    """두 그림을 줄이고 흐리게 한 뒤 견준다. (전체 평균, 가장 다른 구역, mask 밖에서 가장 다른 구역)을 돌려준다."""
    import numpy as np
    from PIL import Image, ImageFilter

    w = 480
    h = max(1, round(w * a.height / a.width))

    def prep(image):
        return np.asarray(image.convert("RGB").resize((w, h), Image.BOX).filter(ImageFilter.GaussianBlur(1.5)), dtype=np.int16)

    delta = np.abs(prep(a) - prep(b)).max(axis=2) / 255.0
    step = 12
    rows, cols = h // step, w // step
    blocks = delta[: rows * step, : cols * step].reshape(rows, step, cols, step).mean(axis=(1, 3))
    outside = blocks.copy()
    for x0, y0, x1, y1 in masks:
        outside[max(0, int(y0 * rows) - 1) : int(math.ceil(y1 * rows)) + 1, max(0, int(x0 * cols) - 1) : int(math.ceil(x1 * cols)) + 1] = 0
    return float(delta.mean()), float(blocks.max()), float(outside.max())


def render_page(page, width):
    import pymupdf
    from PIL import Image

    scale = width / page.rect.width
    pix = page.get_pixmap(matrix=pymupdf.Matrix(scale, scale), alpha=False)
    return Image.frombytes("RGB", (pix.width, pix.height), pix.samples)


def visible_text(pic, rect, svg_doc):
    """잘린 SVG 그림에서 보이는 영역에 든 글자."""
    x0, y0, x1, y1 = pic.clip(rect[2] - rect[0], rect[3] - rect[1])
    return " ".join(w[4] for w in svg_doc[pic.job].get_text("words") if x0 <= (w[0] + w[2]) / 2 <= x1 and y0 <= (w[1] + w[3]) / 2 <= y1)


def svg_lines(pic, rect, svg_doc, to_page):
    """브라우저가 인쇄한 SVG 쪽의 글자 줄을, 슬라이드에서 rect에 놓인 그림의 자리로 옮긴다."""
    frame = to_page(rect)
    clip = pic.clip(rect[2] - rect[0], rect[3] - rect[1])
    kx, ky = frame.width / (clip[2] - clip[0]), frame.height / (clip[3] - clip[1])
    out = []
    for text, (x0, y0, x1, y1) in page_lines(svg_doc[pic.job]):
        box = (frame.x0 + (x0 - clip[0]) * kx, frame.y0 + (y0 - clip[1]) * ky, frame.x0 + (x1 - clip[0]) * kx, frame.y0 + (y1 - clip[1]) * ky)
        if overlap(box, tuple(frame)) > 0:
            out.append((text, box))
    return out


def page_lines(page):
    grouped = {}
    for x0, y0, x1, y1, word, block, line, _ in page.get_text("words"):
        entry = grouped.setdefault((block, line), [[], x0, y0, x1, y1])
        entry[0].append(word)
        entry[1:] = [min(entry[1], x0), min(entry[2], y0), max(entry[3], x1), max(entry[4], y1)]
    return [(" ".join(words), (x0, y0, x1, y1)) for words, x0, y0, x1, y1 in grouped.values()]


class HiddenText:
    """글자를 보이지 않게 얹는다. 글꼴은 글자를 가진 것 가운데 앞의 것을 고르고, 폭은 원래 글자의 상자에 맞춘다."""

    def __init__(self):
        import pymupdf

        self.fonts = []
        windir = os.environ.get("WINDIR", r"C:\Windows")
        for name in ("malgun.ttf", "segoeui.ttf", "arial.ttf", "seguisym.ttf"):
            path = os.path.join(windir, "Fonts", name)
            if os.path.exists(path):
                try:
                    self.fonts.append(pymupdf.Font(fontfile=path))
                except Exception:
                    pass
        self.fonts.append(pymupdf.Font("cjk"))
        self.fonts.append(pymupdf.Font("helv"))
        self.used = False

    def pick(self, ch):
        for font in self.fonts:
            if font.has_glyph(ord(ch)):
                return font
        return None

    def write(self, page, entries):
        import pymupdf

        writer = pymupdf.TextWriter(page.rect)
        written = 0
        for text, (x0, y0, x1, y1) in entries:
            runs = []
            for ch in text:
                font = self.pick(ch) or self.pick(" ")
                ch = ch if self.pick(ch) else " "
                if runs and runs[-1][0] is font:
                    runs[-1][1] += ch
                else:
                    runs.append([font, ch])
            natural = sum(font.text_length(run, 1.0) for font, run in runs)
            if natural <= 0 or x1 - x0 <= 0 or y1 - y0 <= 0:
                continue
            size = max(1.0, min((x1 - x0) / natural, 3 * (y1 - y0)))
            x, base = x0, y1 - 0.22 * (y1 - y0)
            for font, run in runs:
                writer.append((x, base), run, font=font, fontsize=size)
                x += font.text_length(run, size)
            written += 1
        if written:
            writer.write_text(page, render_mode=3)
            self.used = True
        return written


def encode_image(png_path):
    import numpy as np
    from PIL import Image

    image = Image.open(png_path).convert("RGB")
    flat = image.quantize(colors=256, method=Image.Quantize.MEDIANCUT, dither=Image.Dither.NONE)
    error = np.asarray(image, dtype=np.int16) - np.asarray(flat.convert("RGB"), dtype=np.int16)
    mse = float((error.astype(np.float32) ** 2).mean())
    buf = io.BytesIO()
    if mse <= 6.5:
        flat.save(buf, "PNG", optimize=True)
        return buf.getvalue(), "png"
    image.save(buf, "JPEG", quality=90, subsampling=0, optimize=True)
    return buf.getvalue(), "jpeg"


@dataclass
class Check:
    text: float
    native_text: float
    mean: float
    block: float
    outside: float

    def ok(self):
        return self.text >= MIN_TEXT and self.block <= MAX_BLOCK and self.mean <= MAX_MEAN


def check_page(page, slide, size, reference):
    found = norm(page.get_text())
    area = (0, 0, size[0], size[1])
    native = [t for shape in slide.shapes if shape.visible and overlap(shape.rect, area) for t in tokens(shape.text)]
    by_id = {shape.id: shape for shape in slide.shapes}
    svg = []
    masks = []
    for pic in slide.svgs:
        shape = by_id.get(pic.shape_id)
        if shape is not None and shape.visible and overlap(shape.rect, area):
            svg += tokens(pic.text)
            x0, y0, x1, y1 = shape.rect
            masks.append((x0 / size[0], y0 / size[1], x1 / size[0], y1 / size[1]))
    for pic in slide.layout_svgs:
        if pic.frame is None or overlap(pic.frame, area):
            svg += tokens(pic.text)
    mean, block, outside = visual_diff(render_page(page, 960), reference, masks)
    return Check(coverage(native + svg, found), coverage(native, found), mean, block, outside)


def export(args):
    import pymupdf
    from PIL import Image

    deck = Path(args.deck).resolve()
    if not deck.exists():
        raise Fail(f"no such file: {deck}")
    if deck.suffix.lower() not in (".pptx", ".pptm", ".ppsx"):
        raise Fail("only .pptx, .pptm and .ppsx are supported; save a legacy .ppt as .pptx first")
    out = Path(args.output).resolve() if args.output else deck.with_suffix(".pdf")
    if out.exists() and not args.overwrite:
        raise Fail(f"{out} exists; pass --overwrite to replace it")

    out.parent.mkdir(parents=True, exist_ok=True)
    work = Path(args.keep_work).resolve() if args.keep_work else Path(tempfile.mkdtemp(prefix="pptx-pdf-"))
    work.mkdir(parents=True, exist_ok=True)
    opened = []
    try:
        return run_export(args, deck, out, work, opened, pymupdf, Image)
    except BaseException as error:
        release_frames(error)
        raise
    finally:
        for item in reversed(opened):
            try:
                item.close()
            except Exception:
                pass
        if not args.keep_work:
            shutil.rmtree(work, ignore_errors=True)


def run_export(args, deck, out, work, opened, pymupdf, Image):
    """opened에 넣은 문서와 그림은 export가 닫는다."""
    copy = work / ("deck" + deck.suffix.lower())
    shutil.copyfile(deck, copy)
    with zipfile.ZipFile(copy) as z:
        size = slide_size(z)
        found = read_parts(z)
        title = core_title(z)
        fonts = font_report(z)

    warnings = [f"font '{row['font']}' is not installed: {row['effect']}" for row in fonts if row["status"] == "missing"]
    with PowerPoint() as office:
        pres = office.open(copy)
        slides = read_slides(pres, *found)
        shown = [s for s in slides if args.include_hidden or not s.hidden]
        if not shown:
            raise Fail("every slide is hidden; pass --include-hidden")
        if args.include_hidden:
            for slide in slides:
                if slide.hidden:
                    slide.ref.SlideShowTransition.Hidden = 0
        for page, slide in enumerate(shown):
            slide.page = page
            slide.method, slide.notes = plan(slide, size)
            if args.method in ("powerpoint", "raster"):
                slide.method, slide.notes = args.method, []
            elif args.method == "overlay" and slide.method == "raster":
                raise Fail(f"slide {slide.index} cannot use overlay: {'; '.join(slide.notes)}")

        ref_dir = work / "reference"
        ref_dir.mkdir(exist_ok=True)
        ref_w = 1600
        ref_h = round(ref_w * size[1] / size[0])
        for slide in shown:
            slide.ref.Export(str(ref_dir / f"{slide.index}.png"), "PNG", ref_w, ref_h)

        jobs, svg_doc = [], None
        by_id = {s.index: {shape.id: shape for shape in s.shapes} for s in shown}
        for slide in shown:
            for pic in slide.svgs:
                shape = by_id[slide.index].get(pic.shape_id)
                if shape is not None and shape.visible:
                    w, h = shape.rect[2] - shape.rect[0], shape.rect[3] - shape.rect[1]
                    pic.job = len(jobs)
                    jobs.append((pic.svg, *pic.full_size(w, h)))
        seen = set()
        for slide in shown:
            for pic in slide.layout_svgs:
                if pic.frame is not None and id(pic) not in seen:
                    seen.add(id(pic))
                    pic.job = len(jobs)
                    jobs.append((pic.svg, *pic.full_size(pic.frame[2] - pic.frame[0], pic.frame[3] - pic.frame[1])))
        if jobs and args.method != "powerpoint":
            browser = find_browser(args.browser)
            if browser is None:
                raise Fail("the deck holds svg pictures and no Chrome or Edge was found; pass --browser or use --method powerpoint")
            svg_doc = pymupdf.open(print_svgs(jobs, work, browser))
            opened.append(svg_doc)
            if svg_doc.page_count != len(jobs):
                raise Fail("the browser printed a different number of svg pages than expected")
            for slide in shown:
                for pic in slide.svgs:
                    if pic.job >= 0 and any(pic.crop):
                        pic.text = visible_text(pic, by_id[slide.index][pic.shape_id].rect, svg_doc)
                for pic in slide.layout_svgs:
                    if pic.job >= 0 and any(pic.crop):
                        pic.text = visible_text(pic, pic.frame, svg_doc)

        if args.method != "powerpoint":
            for slide in shown:
                for pic in slide.svgs:
                    shape = by_id[slide.index].get(pic.shape_id)
                    if shape is None or not shape.visible:
                        continue
                    try:
                        shape.ref.Visible = 0
                    except Exception:
                        if slide.method == "overlay":
                            slide.method, slide.notes = "raster", ["PowerPoint refused to hide an svg picture"]
        ppt_pdf = work / "powerpoint.pdf"
        pres.ExportAsFixedFormat(str(ppt_pdf), 2, 2, 0, 1, 1, 0, None, 1, "", False, True, True, True, False)
        doc = pymupdf.open(ppt_pdf)
        opened.append(doc)
        if doc.page_count != len(shown):
            raise Fail(f"PowerPoint wrote {doc.page_count} pages for {len(shown)} slides")
        sx, sy = doc[0].rect.width / size[0], doc[0].rect.height / size[1]

        def to_page(rect):
            return pymupdf.Rect(rect[0] * sx, rect[1] * sy, rect[2] * sx, rect[3] * sy)

        for slide in shown:
            if slide.method != "overlay":
                continue
            page = doc[slide.page]
            for pic in sorted(slide.svgs, key=lambda p: by_id[slide.index][p.shape_id].z if p.shape_id in by_id[slide.index] else 0):
                if pic.job < 0:
                    continue
                shape = by_id[slide.index][pic.shape_id]
                w, h = shape.rect[2] - shape.rect[0], shape.rect[3] - shape.rect[1]
                page.show_pdf_page(to_page(shape.rect), svg_doc, pic.job, keep_proportion=False, clip=pymupdf.Rect(pic.clip(w, h)))

        references = {slide.index: Image.open(ref_dir / f"{slide.index}.png") for slide in shown}
        opened.extend(references.values())
        hidden = HiddenText()
        for slide in shown:
            if args.method != "auto" or slide.method == "raster":
                continue
            page = doc[slide.page]
            check = check_page(page, slide, size, references[slide.index])
            if check.native_text < MIN_TEXT:
                added = hidden.write(page, missing_lines(page, slide, to_page))
                if added:
                    slide.notes.append(f"added hidden text for {added} line(s) PowerPoint left out")
            low = []
            for pic in slide.layout_svgs:
                if pic.frame is None:
                    continue
                for info in page.get_image_info():
                    box = info["bbox"]
                    dpi = info["width"] / max(1e-6, box[2] - box[0]) * 72
                    if dpi < MIN_IMAGE_DPI and overlap(box, to_page(pic.frame)) > 0.5 * (box[2] - box[0]) * (box[3] - box[1]):
                        low.append(f"PowerPoint drew a layout svg picture at {dpi:.0f} dpi")
            if check.outside > MAX_BLOCK:
                low.append(f"PowerPoint's PDF page differs from its slide (block {check.outside:.2f})")
            if low:
                slide.method, slide.notes = "raster", sorted(set(low))
            elif svg_doc is not None:
                have = norm(page.get_text())
                lines = [line for pic in slide.layout_svgs if pic.job >= 0 for line in svg_lines(pic, pic.frame, svg_doc, to_page) if any(t not in have for t in tokens(line[0]))]
                added = hidden.write(page, lines)
                if added:
                    slide.notes.append(f"added hidden text for {added} line(s) of a layout svg picture")

        raster = [s for s in shown if s.method == "raster"]
        if raster:
            build_raster_pages(args, raster, size, work, office, copy, doc, svg_doc, by_id, to_page, hidden, pymupdf)

    if hidden.used:
        try:
            doc.subset_fonts()
        except Exception:
            warnings.append("could not subset the font of the hidden text; the file is larger than it needs to be")
    if title:
        doc.set_metadata({"title": title})
    try:
        doc.save(out, garbage=4, deflate=True, use_objstms=1)
    except Exception as error:
        raise Fail(f"cannot write {out}; close it if a viewer has it open ({error})") from error

    final = pymupdf.open(out)
    checks = {slide.index: check_page(final[slide.page], slide, size, references[slide.index]) for slide in shown}
    final.close()
    return report(args, deck, out, shown, slides, checks, fonts, warnings)


def missing_lines(page, slide, to_page):
    have = norm(page.get_text())
    out = []
    for shape in slide.shapes:
        if shape.ref is None or not shape.visible or all(t in have for t in tokens(shape.text)):
            continue
        out += [(text, tuple(to_page(box))) for text, box in shape_lines(shape.ref) if any(t not in have for t in tokens(text))]
    return out


def build_raster_pages(args, raster, size, work, office, copy, doc, svg_doc, by_id, to_page, hidden, pymupdf):
    import img2pdf

    scale = args.width / size[0]
    renders = {}
    if svg_doc is not None:
        cap = 8000

        def png(pic, w, h):
            full_w, full_h = pic.full_size(w, h)
            zoom = min(scale, cap / max(full_w, full_h))
            pix = svg_doc[pic.job].get_pixmap(matrix=pymupdf.Matrix(zoom, zoom), clip=pymupdf.Rect(0, 0, full_w, full_h), alpha=True)
            return pix.tobytes("png")

        for slide in raster:
            for pic in slide.svgs:
                if pic.job >= 0 and sum(1 for other in slide.svgs if other.shape_id == pic.shape_id) == 1:
                    shape = by_id[slide.index][pic.shape_id]
                    renders.setdefault(pic.part, {})[pic.shape_id] = png(pic, shape.rect[2] - shape.rect[0], shape.rect[3] - shape.rect[1])
            for pic in slide.layout_svgs:
                if pic.job >= 0 and pic.shape_id not in renders.get(pic.part, {}):
                    renders.setdefault(pic.part, {})[pic.shape_id] = png(pic, pic.frame[2] - pic.frame[0], pic.frame[3] - pic.frame[1])
    source = copy
    if renders:
        source = work / ("raster" + copy.suffix)
        patch_deck(copy, source, renders)
    sharp = office.open(source) if renders else None
    if sharp is not None and args.include_hidden:
        for slide in raster:
            if slide.hidden:
                sharp.Slides.Item(slide.index).SlideShowTransition.Hidden = 0
    image_dir = work / "raster"
    image_dir.mkdir(exist_ok=True)
    height = round(args.width * size[1] / size[0])
    pages = pymupdf.open()
    for slide in raster:
        target = image_dir / f"{slide.index}.png"
        (sharp.Slides.Item(slide.index) if sharp is not None else slide.ref).Export(str(target), "PNG", args.width, height)
        data, kind = encode_image(target)
        slide.notes.append(f"image stored as {kind}")
        old = doc[slide.page]
        one = pymupdf.open("pdf", img2pdf.convert(data, layout_fun=img2pdf.get_layout_fun((old.rect.width, old.rect.height))))
        page = one[0]
        entries = page_lines(old) + missing_lines(old, slide, to_page)
        if svg_doc is not None:
            for pic in slide.svgs:
                if pic.job >= 0:
                    entries += svg_lines(pic, by_id[slide.index][pic.shape_id].rect, svg_doc, to_page)
            for pic in slide.layout_svgs:
                if pic.job >= 0:
                    entries += svg_lines(pic, pic.frame, svg_doc, to_page)
        hidden.write(page, entries)
        for link in old.get_links():
            if link.get("kind") == pymupdf.LINK_URI:
                page.insert_link({"kind": pymupdf.LINK_URI, "from": link["from"], "uri": link["uri"]})
        pages.insert_pdf(one)
        one.close()
    for i, slide in enumerate(raster):
        doc.delete_page(slide.page)
        doc.insert_pdf(pages, from_page=i, to_page=i, start_at=slide.page, final=0)
    pages.close()


def report(args, deck, out, shown, slides, checks, fonts, warnings):
    rows = []
    failed = 0
    print(f"{'slide':>5} {'page':>4}  {'method':<10} {'text':>5} {'visual':>6}  note")
    for slide in shown:
        check = checks[slide.index]
        note = "; ".join(slide.notes)
        ok = check.ok()
        if not ok:
            failed += 1
            note = ("CHECK: " + ("text is missing; " if check.text < MIN_TEXT else "") + ("looks different from the slide; " if check.block > MAX_BLOCK or check.mean > MAX_MEAN else "") + note).rstrip("; ")
        print(f"{slide.index:>5} {slide.page + 1:>4}  {slide.method:<10} {check.text:>5.2f} {check.block:>6.2f}  {note}")
        rows.append({"slide": slide.index, "page": slide.page + 1, "method": slide.method, "text": round(check.text, 4), "visual_mean": round(check.mean, 4), "visual_block": round(check.block, 4), "ok": ok, "notes": slide.notes})
    hidden = [s.index for s in slides if s not in shown]
    counts = {m: sum(1 for s in shown if s.method == m) for m in ("powerpoint", "overlay", "raster")}
    size_mib = out.stat().st_size / 1048576
    for warning in warnings:
        print(f"warning: {warning}")
    if hidden:
        print(f"skipped hidden slides: {', '.join(map(str, hidden))}")
    print(f"wrote {out}: {len(shown)} pages, {size_mib:.2f} MiB (powerpoint {counts['powerpoint']}, overlay {counts['overlay']}, raster {counts['raster']})")
    if failed:
        print(f"{failed} page(s) need a look: open them next to the slides")
    if args.report:
        Path(args.report).write_text(json.dumps({"deck": str(deck), "pdf": str(out), "bytes": out.stat().st_size, "pages": rows, "hidden_slides": hidden, "fonts": fonts, "warnings": warnings}, ensure_ascii=False, indent=2), encoding="utf-8")
    return 2 if failed else 0


def inspect(args):
    deck = Path(args.deck).resolve()
    with zipfile.ZipFile(deck) as z:
        size = slide_size(z)
        parts = slide_parts(z)
        hidden = [i + 1 for i, part in enumerate(parts) if ET.fromstring(z.read(part)).get("show") in ("0", "false")]
        svgs = {i + 1: svg_pictures(z, part) for i, part in enumerate(parts)}
        layout = sum(len(svg_pictures(z, part)) for part in {p for part in parts for p in layout_chain(z, part)})
        fonts = font_report(z)
    with_svg = [i for i, pics in svgs.items() if pics]
    data = {
        "slides": len(parts),
        "size_in": [round(size[0] / 72, 3), round(size[1] / 72, 3)],
        "hidden_slides": hidden,
        "slides_with_svg": with_svg,
        "svg_pictures": sum(len(p) for p in svgs.values()),
        "svg_pictures_with_text": sum(1 for pics in svgs.values() for p in pics if p.has_text),
        "layout_svg_pictures": layout,
        "fonts": fonts,
    }
    if args.json:
        print(json.dumps(data, ensure_ascii=False, indent=2))
        return 0
    print(f"slides: {data['slides']} ({data['size_in'][0]} x {data['size_in'][1]} in), hidden: {hidden or 'none'}")
    print(f"svg pictures: {data['svg_pictures']} on {len(with_svg)} slide(s), {data['svg_pictures_with_text']} with text, {layout} on layouts or masters")
    print("fonts:")
    for row in fonts:
        print(f"  {row['font']:<28} {row['status']:<10} {row['effect']}  [{', '.join(row['used_in'])}]")
    if with_svg:
        print("expect: slides with svg pictures use overlay, or raster where a shape lies on top of one")
    else:
        print("expect: every slide uses powerpoint unless a check fails")
    return 0


def verify(args):
    import pymupdf
    from PIL import Image

    deck, pdf = Path(args.deck).resolve(), Path(args.pdf).resolve()
    work = Path(tempfile.mkdtemp(prefix="pptx-pdf-"))
    try:
        copy = work / ("deck" + deck.suffix.lower())
        shutil.copyfile(deck, copy)
        with zipfile.ZipFile(copy) as z:
            size = slide_size(z)
            found = read_parts(z)
        doc = pymupdf.open(pdf)
        failed = 0
        with PowerPoint() as office:
            pres = office.open(copy)
            slides = read_slides(pres, *found)
            for slide in slides:
                for pic in slide.svgs + slide.layout_svgs:
                    if any(pic.crop):
                        pic.text = ""
            shown = slides if doc.page_count == len(slides) else [s for s in slides if not s.hidden]
            if doc.page_count != len(shown):
                raise Fail(f"the PDF has {doc.page_count} pages; the deck has {len(slides)} slides, {len([s for s in slides if not s.hidden])} of them shown")
            want = (round(size[0], 1), round(size[1], 1))
            print(f"{'slide':>5} {'page':>4} {'text':>5} {'visual':>6}  note")
            for page, slide in enumerate(shown):
                png = work / f"{slide.index}.png"
                slide.ref.Export(str(png), "PNG", 1600, round(1600 * size[1] / size[0]))
                with Image.open(png) as reference:
                    check = check_page(doc[page], slide, size, reference)
                note = []
                rect = doc[page].rect
                if abs(rect.width / rect.height - size[0] / size[1]) > 0.005:
                    note.append(f"page is {rect.width:.0f} x {rect.height:.0f} pt, slide is {want[0]:.0f} x {want[1]:.0f} pt")
                if check.text < MIN_TEXT:
                    note.append("text is missing")
                if check.block > MAX_BLOCK or check.mean > MAX_MEAN:
                    note.append("looks different from the slide")
                failed += bool(note)
                print(f"{slide.index:>5} {page + 1:>4} {check.text:>5.2f} {check.block:>6.2f}  {'CHECK: ' + '; '.join(note) if note else ''}")
        print(f"{doc.page_count} pages, {pdf.stat().st_size / 1048576:.2f} MiB, {failed} page(s) need a look")
        return 2 if failed else 0
    finally:
        shutil.rmtree(work, ignore_errors=True)


def main():
    parser = Parser(description="Export a PowerPoint deck to a searchable, high-resolution PDF.")
    sub = parser.add_subparsers(dest="command", required=True)

    p = sub.add_parser("export", help="write the PDF and check every page against the slide")
    p.add_argument("deck")
    p.add_argument("-o", "--output", help="PDF path; default is the deck's name with .pdf")
    p.add_argument("--method", choices=("auto", "powerpoint", "overlay", "raster"), default="auto", help="auto picks per slide; the others force one method for every slide")
    p.add_argument("--width", type=int, default=2880, help="pixel width of raster pages (default 2880)")
    p.add_argument("--include-hidden", action="store_true", help="export hidden slides too")
    p.add_argument("--overwrite", action="store_true", help="replace an existing PDF")
    p.add_argument("--browser", help="path to Chrome or Edge; default is the installed one")
    p.add_argument("--report", help="write the per-page result as JSON")
    p.add_argument("--keep-work", help="keep intermediate files in this directory")
    p.set_defaults(run=export)

    p = sub.add_parser("inspect", help="list fonts and svg pictures without opening PowerPoint")
    p.add_argument("deck")
    p.add_argument("--json", action="store_true")
    p.set_defaults(run=inspect)

    p = sub.add_parser("verify", help="check an existing PDF against the deck")
    p.add_argument("deck")
    p.add_argument("pdf")
    p.set_defaults(run=verify)

    args = parser.parse_args()
    for stream in (sys.stdout, sys.stderr):
        if hasattr(stream, "reconfigure"):
            stream.reconfigure(encoding="utf-8", errors="replace")
    try:
        sys.exit(args.run(args))
    except Fail as error:
        print(f"error: {error}", file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
