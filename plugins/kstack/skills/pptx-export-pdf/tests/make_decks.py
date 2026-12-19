# /// script
# requires-python = ">=3.10"
# dependencies = ["python-pptx>=1.0", "pillow>=10"]
# ///
"""pptx_pdf.py를 시험할 덱을 만든다.

uv run make_decks.py <out dir> [--font "Malgun Gothic"] [--tag ttf]

덱마다 변환 방식이 갈리는 조건을 담는다.
plain: 도형, 표, 차트, 사진, 기울인 글상자, 숨긴 슬라이드. svg-body: 제목과 SVG 그림 한 장으로 된 슬라이드.
mixed: 4:3 크기, SVG 위에 겹친 도형, 글만 있는 슬라이드.
svg-cases: 잘린 SVG, 회전한 SVG, 서로 겹친 SVG, group 안의 SVG, 도형 위의 SVG, script가 든 SVG, 숨긴 group 안의 SVG.
layout-band: layout에 놓인 큰 SVG. layout-logo: layout에 놓인 작은 SVG.
inherit: master와 layout에 놓인 글자가 든 SVG, 그 그림을 숨기는 슬라이드와 layout.
"""
import argparse
import io
import random
import re
import zipfile
from pathlib import Path

from PIL import Image, ImageFilter
from pptx import Presentation
from pptx.chart.data import CategoryChartData
from pptx.dml.color import RGBColor
from pptx.enum.chart import XL_CHART_TYPE
from pptx.enum.shapes import MSO_CONNECTOR, MSO_SHAPE
from pptx.opc.constants import RELATIONSHIP_TYPE as RT
from pptx.opc.package import Part
from pptx.opc.packuri import PackURI
from pptx.util import Inches, Pt

SVG_NS = "http://schemas.microsoft.com/office/drawing/2016/SVG/main"
A_NS = "http://schemas.openxmlformats.org/drawingml/2006/main"
P_NS = "http://schemas.openxmlformats.org/presentationml/2006/main"
R_NS = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"

INK = RGBColor(0x0F, 0x17, 0x2A)
MUTE = RGBColor(0x64, 0x74, 0x8B)
BLUE = RGBColor(0x25, 0x63, 0xEB)
GREEN = RGBColor(0x05, 0x96, 0x69)


def png_bytes(image):
    buf = io.BytesIO()
    image.save(buf, "PNG")
    return buf.getvalue()


def placeholder_png():
    return png_bytes(Image.new("RGB", (8, 8), (200, 200, 200)))


def photo_png(w=1600, h=900, seed=7):
    rnd = random.Random(seed)
    small = Image.new("RGB", (32, 18))
    small.putdata([(rnd.randrange(30, 230), rnd.randrange(60, 200), rnd.randrange(90, 250)) for _ in range(32 * 18)])
    image = small.resize((w, h), Image.BICUBIC).filter(ImageFilter.GaussianBlur(6))
    noise = Image.effect_noise((w, h), 18).convert("RGB")
    return png_bytes(Image.blend(image, noise, 0.08))


def diagram_svg(font, heading, w=1243, h=560):
    card = (
        '<rect x="{x}" y="{y}" width="250" height="120" rx="12" fill="#FFFFFF" stroke="#CBD5E1"/>'
        '<rect x="{x}" y="{y}" width="250" height="34" rx="12" fill="url(#g)"/>'
        '<text x="{tx}" y="{ty}" font-size="15" font-weight="700" fill="#FFFFFF">{name}</text>'
        '<text x="{tx}" y="{ty2}" font-size="13" fill="#334155">{line1}</text>'
        '<text x="{tx}" y="{ty3}" font-size="13" fill="#64748B">{line2}</text>'
    )
    cards = [
        (40, "API 게이트웨이", "요청 검증과 라우팅", "rate limit 600/min"),
        (350, "주문 서비스", "주문 생성, 상태 변경", "PostgreSQL 16"),
        (660, "결제 worker", "큐에서 꺼내 순서대로 처리", "retry 3회, backoff 2s"),
        (970, "알림", "WebSocket으로 push", "평균 지연 120 ms"),
    ]
    parts = [
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="0 0 {w} {h}" font-family="\'{font}\',sans-serif">',
        "<defs>"
        '<linearGradient id="g" x1="0" y1="0" x2="1" y2="0"><stop offset="0" stop-color="#4F46E5"/><stop offset="1" stop-color="#2563EB"/></linearGradient>'
        '<marker id="arrow" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" orient="auto"><path d="M0 0L10 5L0 10z" fill="#475569"/></marker>'
        '<clipPath id="c"><circle cx="1150" cy="440" r="60"/></clipPath>'
        "</defs>",
        f'<rect x="0.5" y="0.5" width="{w - 1}" height="{h - 1}" rx="14" fill="#EEF2FF" stroke="#C7D2FE"/>',
        f'<text x="40" y="52" font-size="22" font-weight="700" fill="#0F172A">{heading}</text>',
    ]
    for x, name, line1, line2 in cards:
        parts.append(card.format(x=x, y=90, tx=x + 16, ty=113, ty2=152, ty3=180, name=name, line1=line1, line2=line2))
    for x in (290, 600, 910):
        parts.append(f'<path d="M{x} 150H{x + 56}" stroke="#475569" stroke-width="2" fill="none" marker-end="url(#arrow)"/>')
    parts.append('<rect x="40" y="260" width="760" height="250" rx="12" fill="#0F172A"/>')
    code = ['POST /orders  {"sku": "A-1042", "qty": 3}', "-> 202 Accepted", "queue.push(order_id)  # 주문 ID만 전달", "worker: charge(order) -> notify(user)"]
    for i, line in enumerate(code):
        parts.append(f'<text x="64" y="{304 + i * 34}" font-family="Consolas,monospace" font-size="17" fill="#E2E8F0" xml:space="preserve">{line}</text>')
    parts.append('<g clip-path="url(#c)"><rect x="1080" y="370" width="140" height="140" fill="url(#g)"/><rect x="1080" y="440" width="140" height="70" fill="#059669"/></g>')
    parts.append('<text x="840" y="300" font-size="15" font-weight="700" fill="#0F172A">처리량 변화</text>')
    parts.append('<text x="840" y="330" font-size="13" fill="#334155">개선 전 420 req/s</text>')
    parts.append('<text x="840" y="356" font-size="13" fill="#334155">개선 후 1,180 req/s</text>')
    parts.append("</svg>")
    return "".join(parts)


def cover_svg(w=450, h=420):
    rects = "".join(
        f'<rect x="{30 + (i % 2) * 160}" y="{20 + i * 78}" width="230" height="56" rx="12" fill="#FFFFFF" fill-opacity="{0.10 + 0.04 * (i % 2)}"/>'
        for i in range(5)
    )
    return f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="0 0 {w} {h}">{rects}</svg>'


def add_svg_picture(slide, svg, left, top, width, height, shapes=None):
    """shapes에 group의 shapes를 주면 그 group 안에 넣는다."""
    pic = (slide.shapes if shapes is None else shapes).add_picture(io.BytesIO(placeholder_png()), left, top, width, height)
    package = slide.part.package
    n = sum(1 for p in package.iter_parts() if str(p.partname).endswith(".svg")) + 1
    part = Part(PackURI(f"/ppt/media/svg{n}.svg"), "image/svg+xml", package, svg.encode("utf-8"))
    rid = slide.part.relate_to(part, RT.IMAGE)
    blip = pic._element.find(f".//{{{A_NS}}}blip")
    ext_lst = blip.makeelement(f"{{{A_NS}}}extLst", {})
    ext = ext_lst.makeelement(f"{{{A_NS}}}ext", {"uri": "{96DAC541-7B7A-43D3-8B79-37D633B846F1}"})
    svg_blip = ext.makeelement(f"{{{SVG_NS}}}svgBlip", {f"{{{R_NS}}}embed": rid}, nsmap={"asvg": SVG_NS})
    ext.append(svg_blip)
    ext_lst.append(ext)
    blip.append(ext_lst)
    return pic


def textbox(slide, left, top, width, height, text, size=16, bold=False, color=INK, align=None):
    box = slide.shapes.add_textbox(left, top, width, height)
    frame = box.text_frame
    frame.word_wrap = True
    for i, line in enumerate(text.split("\n")):
        para = frame.paragraphs[0] if i == 0 else frame.add_paragraph()
        if align is not None:
            para.alignment = align
        run = para.add_run()
        run.text = line
        run.font.size = Pt(size)
        run.font.bold = bold
        run.font.color.rgb = color
    return box


def slide_number(slide, prs):
    box = slide.shapes.add_textbox(prs.slide_width - Inches(1.3), prs.slide_height - Inches(0.45), Inches(0.9), Inches(0.3))
    para = box.text_frame.paragraphs[0]
    fld = para._p.makeelement(f"{{{A_NS}}}fld", {"id": "{B6F15528-21DE-4FAA-801E-634DDDAF4B2B}", "type": "slidenum"})
    rpr = fld.makeelement(f"{{{A_NS}}}rPr", {"lang": "en-US", "sz": "1000"})
    text = fld.makeelement(f"{{{A_NS}}}t", {})
    text.text = "‹#›"
    fld.append(rpr)
    fld.append(text)
    para._p.append(fld)


def hide(shape):
    shape._element.find(f".//{{{P_NS}}}cNvPr").set("hidden", "1")


def background(slide, rgb):
    fill = slide.background.fill
    fill.solid()
    fill.fore_color.rgb = rgb


def set_theme_fonts(path, font):
    src = zipfile.ZipFile(path)
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", zipfile.ZIP_DEFLATED) as dst:
        for item in src.infolist():
            data = src.read(item.filename)
            if re.fullmatch(r"ppt/theme/theme\d+\.xml", item.filename):
                xml = data.decode("utf-8")
                xml = re.sub(r'(<a:(?:major|minor)Font>\s*<a:latin typeface=")[^"]*"', rf'\g<1>{font}"', xml)
                xml = re.sub(r'(<a:ea typeface=")[^"]*"', rf'\g<1>{font}"', xml)
                xml = re.sub(r'(<a:font script="Hang" typeface=")[^"]*"', rf'\g<1>{font}"', xml)
                data = xml.encode("utf-8")
            dst.writestr(item, data)
    src.close()
    Path(path).write_bytes(buf.getvalue())


def icon_svg():
    return (
        '<svg xmlns="http://www.w3.org/2000/svg" width="96" height="96" viewBox="0 0 96 96">'
        '<circle cx="48" cy="48" r="44" fill="#059669"/><path d="M28 50l14 14 28-32" fill="none" stroke="#FFFFFF" stroke-width="9" stroke-linecap="round" stroke-linejoin="round"/></svg>'
    )


def script_svg(font):
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" width="600" height="200" viewBox="0 0 600 200" font-family="\'{font}\',sans-serif">'
        '<rect width="600" height="200" rx="12" fill="#FEF3C7"/><text id="t" x="30" y="110" font-size="30" font-weight="700" fill="#92400E">SAFEMARK 원래 글자</text>'
        '<image href="http://192.0.2.1/tracker.png" x="0" y="0" width="1" height="1"/>'
        '<script>document.getElementById("t").textContent = "SCRIPTRAN";</script></svg>'
    )


def band_svg(font, text="BANDMARK 서비스 구조 검토", w=1333, h=90):
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="0 0 {w} {h}" font-family="\'{font}\',sans-serif">'
        '<defs><linearGradient id="b" x1="0" y1="0" x2="1" y2="0"><stop offset="0" stop-color="#0F172A"/><stop offset="1" stop-color="#4F46E5"/></linearGradient></defs>'
        f'<rect width="{w}" height="{h}" fill="url(#b)"/><text x="40" y="54" font-size="26" font-weight="700" fill="#FFFFFF">{text}</text></svg>'
    )


def add_layout_svg(prs, layout, svg, left, top, width, height):
    """python-pptx는 layout에 그림을 넣지 못한다. 임시 슬라이드에 만든 그림을 layout으로 옮긴다."""
    slide = prs.slides.add_slide(prs.slide_layouts[6])
    element = add_svg_picture(slide, svg, left, top, width, height)._element
    for node in (element.find(f".//{{{A_NS}}}blip"), element.find(f".//{{{SVG_NS}}}svgBlip")):
        part = slide.part.related_part(node.get(f"{{{R_NS}}}embed"))
        node.set(f"{{{R_NS}}}embed", layout.part.relate_to(part, RT.IMAGE))
    tree = layout.shapes._spTree
    used = [int(node.get("id")) for node in tree.iter() if node.tag.endswith("}cNvPr")]
    element.find(f".//{{{P_NS}}}cNvPr").set("id", str(max(used) + 1))
    tree.append(element)
    last = prs.slides._sldIdLst[-1]
    prs.part.drop_rel(last.rId)
    prs.slides._sldIdLst.remove(last)


def wide():
    prs = Presentation()
    prs.slide_width = Inches(13.333)
    prs.slide_height = Inches(7.5)
    return prs


def title_only(prs, text):
    slide = prs.slides.add_slide(prs.slide_layouts[5])
    slide.shapes.title.text = text
    return slide


def make_plain(path, font):
    prs = wide()

    slide = prs.slides.add_slide(prs.slide_layouts[0])
    slide.shapes.title.text = "주문 처리 서비스 개선안"
    slide.placeholders[1].text = "Order pipeline review 2030"

    slide = prs.slides.add_slide(prs.slide_layouts[1])
    slide.shapes.title.text = "현재 구조의 문제"
    body = slide.placeholders[1].text_frame
    body.text = "주문 생성과 결제가 한 트랜잭션에 묶여 있음"
    for text, level in [("결제 지연이 주문 API의 응답 시간에 그대로 반영", 1), ("Retry 정책이 서비스마다 다름", 0), ("backoff 없이 즉시 3회 재시도", 1), ("알림은 5초 polling", 0)]:
        para = body.add_paragraph()
        para.text = text
        para.level = level

    slide = title_only(prs, "도형과 연결선")
    box = slide.shapes.add_shape(MSO_SHAPE.ROUNDED_RECTANGLE, Inches(0.8), Inches(2.0), Inches(3.2), Inches(1.4))
    box.fill.solid()
    box.fill.fore_color.rgb = BLUE
    box.text_frame.text = "API 게이트웨이"
    oval = slide.shapes.add_shape(MSO_SHAPE.OVAL, Inches(5.0), Inches(2.0), Inches(2.6), Inches(1.4))
    oval.fill.gradient()
    oval.text_frame.text = "Queue"
    line = slide.shapes.add_connector(MSO_CONNECTOR.STRAIGHT, Inches(4.0), Inches(2.7), Inches(5.0), Inches(2.7))
    line.line.color.rgb = INK
    tilted = textbox(slide, Inches(8.4), Inches(2.2), Inches(3.6), Inches(0.8), "기울인 글상자 rotated", 20, True, GREEN)
    tilted.rotation = -8
    group = slide.shapes.add_group_shape()
    for i, name in enumerate(["worker A", "worker B", "worker C"]):
        item = group.shapes.add_shape(MSO_SHAPE.RECTANGLE, Inches(0.8 + i * 2.4), Inches(4.4), Inches(2.1), Inches(0.9))
        item.fill.solid()
        item.fill.fore_color.rgb = GREEN
        item.text_frame.text = name
    textbox(slide, Inches(0.8), Inches(5.7), Inches(11), Inches(0.9), "여러 줄 문단입니다. 줄 간격 1.3배로 두 줄 이상 이어지도록 문장을 길게 씁니다. The quick brown fox jumps over the lazy dog, and then keeps running along the river bank until the line wraps.", 14).text_frame.paragraphs[0].line_spacing = 1.3

    slide = title_only(prs, "표")
    rows = [("구성 요소", "역할", "언어", "지연 p95"), ("gateway", "인증, 라우팅", "Go", "12 ms"), ("orders", "주문 상태 관리", "Kotlin", "48 ms"), ("payments", "결제 승인", "Rust", "310 ms")]
    table = slide.shapes.add_table(len(rows), 4, Inches(0.8), Inches(1.9), Inches(11.5), Inches(3.2)).table
    for r, row in enumerate(rows):
        for c, value in enumerate(row):
            table.cell(r, c).text = value

    slide = title_only(prs, "차트")
    data = CategoryChartData()
    data.categories = ["1분기", "2분기", "3분기", "4분기"]
    data.add_series("처리량 req/s", (420, 610, 880, 1180))
    data.add_series("오류율 x1000", (31, 22, 14, 9))
    frame = slide.shapes.add_chart(XL_CHART_TYPE.COLUMN_CLUSTERED, Inches(0.8), Inches(1.8), Inches(11.5), Inches(5.0), data)
    frame.chart.has_legend = True
    frame.chart.has_title = True
    frame.chart.chart_title.text_frame.text = "분기별 처리량"

    slide = title_only(prs, "사진")
    slide.shapes.add_picture(io.BytesIO(photo_png()), Inches(0.8), Inches(1.8), Inches(7.6), Inches(4.275))
    textbox(slide, Inches(8.8), Inches(2.0), Inches(3.8), Inches(2.0), "사진 옆의 설명 글\nCaption beside the photo", 16)

    slide = title_only(prs, "숨긴 슬라이드")
    textbox(slide, Inches(0.8), Inches(2.0), Inches(8), Inches(1), "이 슬라이드는 출력에서 빠져야 함 HIDDENMARK", 18)
    slide._element.set("show", "0")

    slide = title_only(prs, "글자 서식")
    box = slide.shapes.add_textbox(Inches(0.8), Inches(1.9), Inches(11.5), Inches(3))
    box.text_frame.word_wrap = True
    para = box.text_frame.paragraphs[0]
    for text, size, bold, color in [("큰 글자 ", 32, True, BLUE), ("보통 글자 mixed ", 18, False, INK), ("작은 글자", 12, False, MUTE)]:
        run = para.add_run()
        run.text = text
        run.font.size = Pt(size)
        run.font.bold = bold
        run.font.color.rgb = color
    para = box.text_frame.add_paragraph()
    run = para.add_run()
    run.text = "E = mc"
    run.font.size = Pt(24)
    sup = para.add_run()
    sup.text = "2"
    sup.font.size = Pt(24)
    sup.font._element.set("baseline", "30000")
    for slide in prs.slides:
        slide_number(slide, prs)

    prs.save(path)
    if font:
        set_theme_fonts(path, font)


def make_svg_body(path, font):
    prs = wide()

    slide = prs.slides.add_slide(prs.slide_layouts[6])
    background(slide, INK)
    textbox(slide, Inches(0.8), Inches(2.3), Inches(7.4), Inches(1.6), "주문 처리 서비스\n구조 개선 검토", 31, True, RGBColor(0xFF, 0xFF, 0xFF))
    textbox(slide, Inches(0.8), Inches(5.6), Inches(7.4), Inches(0.5), "Architecture review", 15, False, RGBColor(0xCB, 0xD5, 0xE1))
    add_svg_picture(slide, cover_svg(), Inches(8.3), Inches(1.6), Inches(4.5), Inches(4.2))

    headings = ["요청이 처리되는 순서", "큐를 쓰는 이유", "알림 경로"]
    for heading in headings:
        slide = prs.slides.add_slide(prs.slide_layouts[6])
        background(slide, RGBColor(0xF8, 0xFA, 0xFC))
        textbox(slide, Inches(0.45), Inches(0.36), Inches(12.4), Inches(0.6), f"{heading}: data flow", 25, True)
        add_svg_picture(slide, diagram_svg(font or "Malgun Gothic", heading), Inches(0.45), Inches(1.12), Inches(12.43), Inches(5.6))
        slide_number(slide, prs)

    slide = prs.slides.add_slide(prs.slide_layouts[6])
    background(slide, RGBColor(0xF8, 0xFA, 0xFC))
    textbox(slide, Inches(0.45), Inches(0.36), Inches(12.4), Inches(0.6), "SVG와 사진이 함께 있는 슬라이드", 25, True)
    add_svg_picture(slide, diagram_svg(font or "Malgun Gothic", "왼쪽 그림", 1243, 560), Inches(0.45), Inches(1.3), Inches(7.2), Inches(3.244))
    slide.shapes.add_picture(io.BytesIO(photo_png(1200, 900, 11)), Inches(8.0), Inches(1.3), Inches(4.8), Inches(3.6))
    slide_number(slide, prs)

    prs.save(path)
    if font:
        set_theme_fonts(path, font)


def make_mixed(path, font):
    prs = Presentation()

    slide = title_only(prs, "SVG 위에 겹친 도형")
    add_svg_picture(slide, diagram_svg(font or "Malgun Gothic", "아래에 깔린 그림", 1243, 560), Inches(0.4), Inches(1.6), Inches(9.2), Inches(4.145))
    badge = slide.shapes.add_shape(MSO_SHAPE.ROUNDED_RECTANGLE, Inches(6.4), Inches(3.9), Inches(2.9), Inches(1.0))
    badge.fill.solid()
    badge.fill.fore_color.rgb = RGBColor(0xEA, 0x58, 0x0C)
    badge.text_frame.text = "위에 놓인 도형 OVERLAY"

    slide = prs.slides.add_slide(prs.slide_layouts[6])
    slide.shapes.add_picture(io.BytesIO(photo_png(1600, 1200, 3)), 0, 0, prs.slide_width, prs.slide_height)
    textbox(slide, Inches(0.6), Inches(5.6), Inches(8.8), Inches(1.2), "사진 위의 제목 Full bleed photo", 30, True, RGBColor(0xFF, 0xFF, 0xFF))

    slide = prs.slides.add_slide(prs.slide_layouts[6])
    background(slide, RGBColor(0xFF, 0xFF, 0xFF))
    textbox(slide, Inches(0.6), Inches(0.5), Inches(8.8), Inches(0.8), "글만 있는 슬라이드", 28, True)
    body = textbox(
        slide, Inches(0.6), Inches(1.6), Inches(8.8), Inches(4.5),
        "첫 문단입니다. 결제 worker는 큐에서 주문 ID를 꺼내 순서대로 처리하고, 실패하면 2초 간격으로 세 번까지 다시 시도합니다.\n"
        "Second paragraph in English. The gateway validates each request, attaches the verified user ID, and forwards it to the order service.\n"
        "숫자와 기호: 1,180 req/s, p95 48 ms, 99.95%",
        16,
    )
    for para in body.text_frame.paragraphs:
        para.line_spacing = 1.2

    slide = title_only(prs, "표와 차트")
    table = slide.shapes.add_table(3, 3, Inches(0.5), Inches(1.6), Inches(4.3), Inches(1.6)).table
    for r, row in enumerate([("항목", "이전", "이후"), ("처리량", "420", "1,180"), ("오류율", "3.1%", "0.9%")]):
        for c, value in enumerate(row):
            table.cell(r, c).text = value
    data = CategoryChartData()
    data.categories = ["gateway", "orders", "payments"]
    data.add_series("p95 ms", (12, 48, 310))
    slide.shapes.add_chart(XL_CHART_TYPE.BAR_CLUSTERED, Inches(5.0), Inches(1.6), Inches(4.6), Inches(4.6), data)

    prs.save(path)
    if font:
        set_theme_fonts(path, font)


def make_svg_cases(path, font):
    prs = wide()
    face = font or "Malgun Gothic"
    light = RGBColor(0xF8, 0xFA, 0xFC)

    def blank(title):
        slide = prs.slides.add_slide(prs.slide_layouts[6])
        background(slide, light)
        textbox(slide, Inches(0.45), Inches(0.36), Inches(12.4), Inches(0.6), title, 25, True)
        return slide

    slide = blank("잘린 SVG")
    full_w, full_h = 12.43, 5.6
    pic = add_svg_picture(slide, diagram_svg(face, "잘려서 보이지 않는 제목"), Inches(0.45), Inches(1.2), Inches(full_w * 0.7), Inches(full_h * 0.8))
    pic.crop_left, pic.crop_right, pic.crop_top, pic.crop_bottom = 0.2, 0.1, 0.15, 0.05

    slide = blank("회전한 SVG")
    add_svg_picture(slide, diagram_svg(face, "돌린 그림"), Inches(1.6), Inches(1.6), Inches(9.944), Inches(4.48)).rotation = 6

    slide = blank("서로 겹친 SVG")
    add_svg_picture(slide, diagram_svg(face, "아래 그림"), Inches(0.45), Inches(1.2), Inches(9.0), Inches(4.055))
    add_svg_picture(slide, diagram_svg(face, "위 그림 TOPMARK"), Inches(4.4), Inches(3.2), Inches(8.4), Inches(3.785))

    slide = blank("group 안의 SVG")
    def filled_box(shapes, left, top, text):
        box = shapes.add_shape(MSO_SHAPE.ROUNDED_RECTANGLE, left, top, Inches(3.9), Inches(1.4))
        box.fill.solid()
        box.fill.fore_color.rgb = BLUE
        box.text_frame.text = text

    group = slide.shapes.add_group_shape()
    add_svg_picture(slide, diagram_svg(face, "group 안의 그림"), Inches(0.45), Inches(1.3), Inches(8.0), Inches(3.604), group.shapes)
    filled_box(group.shapes, Inches(8.8), Inches(1.3), "group 안의 도형 GROUPMARK")

    slide = blank("도형 위의 SVG 아이콘")
    card = slide.shapes.add_shape(MSO_SHAPE.ROUNDED_RECTANGLE, Inches(0.8), Inches(1.6), Inches(5.2), Inches(2.2))
    card.fill.solid()
    card.fill.fore_color.rgb = RGBColor(0xE0, 0xE7, 0xFF)
    card.line.fill.background()
    add_svg_picture(slide, icon_svg(), Inches(1.1), Inches(2.2), Inches(1.0), Inches(1.0))
    textbox(slide, Inches(2.4), Inches(2.3), Inches(3.4), Inches(0.8), "배포 검증 완료 ICONMARK", 18, True)

    slide = blank("script가 든 SVG")
    add_svg_picture(slide, script_svg(face), Inches(0.8), Inches(1.6), Inches(7.5), Inches(2.5))

    slide = blank("숨긴 group 안의 SVG")
    group = slide.shapes.add_group_shape()
    add_svg_picture(slide, band_svg(face, "HIDDENGROUPSVG", 600, 90), Inches(0.45), Inches(1.6), Inches(6.0), Inches(0.9), group.shapes)
    filled_box(group.shapes, Inches(8.8), Inches(1.6), "HIDDENGROUPBOX")
    hide(group)

    slide = blank("보이는 group 안의 숨긴 group")
    outer = slide.shapes.add_group_shape()
    filled_box(outer.shapes, Inches(8.8), Inches(4.0), "보이는 도형 OUTERMARK")
    inner = outer.shapes.add_group_shape()
    add_svg_picture(slide, band_svg(face, "NESTEDSVG", 600, 90), Inches(0.45), Inches(1.6), Inches(6.0), Inches(0.9), inner.shapes)
    filled_box(inner.shapes, Inches(8.8), Inches(1.6), "NESTEDBOX")
    hide(inner)

    for slide in prs.slides:
        slide_number(slide, prs)
    prs.save(path)
    if font:
        set_theme_fonts(path, font)


def make_layout(path, font, band):
    prs = wide()
    layout = prs.slide_layouts[5]
    if band:
        add_layout_svg(prs, layout, band_svg(font or "Malgun Gothic"), 0, prs.slide_height - Inches(0.9), prs.slide_width, Inches(0.9))
    else:
        add_layout_svg(prs, layout, icon_svg(), prs.slide_width - Inches(1.2), Inches(0.3), Inches(0.8), Inches(0.8))
    for title in ("layout의 SVG 첫 장", "layout의 SVG 둘째 장"):
        slide = prs.slides.add_slide(layout)
        slide.shapes.title.text = title
        textbox(slide, Inches(0.8), Inches(2.2), Inches(10), Inches(1.2), "본문 글 BODYMARK\nSecond line of the body", 18)
    prs.save(path)
    if font:
        set_theme_fonts(path, font)


def make_inherit(path, font):
    prs = wide()
    face = font or "Malgun Gothic"
    left, right, top, size = Inches(0.4), Inches(11.0), Inches(6.5), (Inches(1.8), Inches(0.48))
    add_layout_svg(prs, prs.slide_master, band_svg(face, "MASTERMARK", 300, 80), left, top, *size)
    shown, quiet, hidden = prs.slide_layouts[5], prs.slide_layouts[6], prs.slide_layouts[3]
    add_layout_svg(prs, shown, band_svg(face, "LAYOUTMARK", 300, 80), right, top, *size)
    add_layout_svg(prs, quiet, band_svg(face, "QUIETMARK", 300, 80), right, top, *size)
    quiet._element.set("showMasterSp", "0")
    add_layout_svg(prs, hidden, band_svg(face, "HIDDENLAYOUTMARK", 300, 80), right, top, *size)
    hidden.shapes._spTree[-1].find(f".//{{{P_NS}}}cNvPr").set("hidden", "1")

    prs.slides.add_slide(shown).shapes.title.text = "master와 layout의 SVG"
    slide = prs.slides.add_slide(shown)
    slide.shapes.title.text = "배경 그림을 숨긴 슬라이드"
    slide._element.set("showMasterSp", "0")
    slide = prs.slides.add_slide(quiet)
    textbox(slide, Inches(0.8), Inches(2.2), Inches(10), Inches(1.2), "master의 도형을 숨긴 layout", 18)
    prs.slides.add_slide(hidden).shapes.title.text = "layout의 숨긴 SVG"
    prs.save(path)
    if font:
        set_theme_fonts(path, font)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("out")
    parser.add_argument("--font", default="", help="theme font for Latin and East Asian text; empty keeps the template's Calibri")
    parser.add_argument("--tag", default="", help="suffix added to the file names")
    args = parser.parse_args()
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    suffix = f"-{args.tag}" if args.tag else ""
    makers = [
        ("plain", make_plain),
        ("svg-body", make_svg_body),
        ("mixed", make_mixed),
        ("svg-cases", make_svg_cases),
        ("layout-band", lambda path, font: make_layout(path, font, True)),
        ("layout-logo", lambda path, font: make_layout(path, font, False)),
        ("inherit", make_inherit),
    ]
    for name, make in makers:
        path = out / f"{name}{suffix}.pptx"
        make(str(path), args.font)
        print(path)


if __name__ == "__main__":
    main()
