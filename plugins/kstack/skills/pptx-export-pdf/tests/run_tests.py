# /// script
# requires-python = ">=3.10"
# dependencies = ["pymupdf>=1.24", "pywin32>=306; sys_platform == 'win32'"]
# ///
"""pptx_pdf.py가 약속한 대로 동작하는지 시험용 덱으로 확인한다.

uv run run_tests.py [--font "Pretendard"] [--keep DIR]

Windows, PowerPoint, Chrome 또는 Edge, uv가 있어야 한다. 없으면 건너뛴다.
--font에 CFF(OTF) 글꼴 이름을 주면 그 글꼴로 만든 덱도 같은 기대값으로 확인한다.
"""
import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unicodedata
from pathlib import Path

HERE = Path(__file__).resolve().parent
TOOL = HERE.parent / "scripts" / "pptx_pdf.py"

EXPECT = {
    "plain": {"methods": "PPPPPPP", "has": ["기울인 글상자", "분기별 처리량", "payments", "E = mc"], "lacks": ["HIDDENMARK"]},
    "svg-body": {"methods": "OOOOO", "has": ["결제 worker", "queue.push(order_id)", "구조 개선 검토"], "lacks": []},
    "mixed": {"methods": "RPPP", "has": ["OVERLAY", "결제 worker", "Full bleed photo", "99.95%"], "lacks": []},
    "svg-cases": {
        "methods": "OROOOOPP",
        "has": ["주문 생성, 상태 변경", "TOPMARK", "GROUPMARK", "ICONMARK", "돌린 그림", "SAFEMARK", "OUTERMARK"],
        "lacks": ["SCRIPTRAN", "HIDDENGROUPSVG", "HIDDENGROUPBOX", "NESTEDSVG", "NESTEDBOX"],
    },
    "layout-band": {"methods": "RR", "has": ["BANDMARK", "BODYMARK"], "lacks": []},
    "layout-logo": {"methods": "PP", "has": ["BODYMARK"], "lacks": []},
    "inherit": {
        "methods": "PPPP",
        "has": ["MASTERMARK", "LAYOUTMARK", "QUIETMARK"],
        "lacks": ["HIDDENLAYOUTMARK"],
        "per_page": [["MASTERMARK", "LAYOUTMARK"], [], ["QUIETMARK"], ["MASTERMARK"]],
    },
}

passed = 0


def ok(message):
    global passed
    passed += 1
    print(f"ok   {message}")


def fail(message):
    print(f"FAIL {message}", file=sys.stderr)
    sys.exit(1)


def expect(condition, message):
    if condition:
        ok(message)
    else:
        fail(message)


def squeeze(text):
    return "".join(ch for ch in unicodedata.normalize("NFKC", text) if not ch.isspace())


def run(*args, env=None):
    done = subprocess.run(["uv", "run", "-q", str(TOOL), *map(str, args)], capture_output=True, text=True, encoding="utf-8", errors="replace", env=env)
    return done.returncode, done.stdout + done.stderr


def pdf_text(path):
    import pymupdf

    with pymupdf.open(path) as doc:
        return squeeze(" ".join(page.get_text() for page in doc)), doc.page_count, doc[0].rect.width / doc[0].rect.height


def page_texts(path):
    import pymupdf

    with pymupdf.open(path) as doc:
        return [squeeze(page.get_text()) for page in doc]


def methods(report):
    return "".join({"powerpoint": "P", "overlay": "O", "raster": "R"}[page["method"]] for page in report["pages"])


def check_decks(decks, out, tag):
    for name, want in EXPECT.items():
        deck = decks / f"{name}{tag}.pptx"
        pdf, report_path = out / f"{name}{tag}.pdf", out / f"{name}{tag}.json"
        code, log = run("export", deck, "-o", pdf, "--report", report_path)
        expect(code == 0, f"{deck.name}: every page passes its checks\n{log if code else ''}".rstrip())
        report = json.loads(report_path.read_text(encoding="utf-8"))
        expect(methods(report) == want["methods"], f"{deck.name}: methods {methods(report)} == {want['methods']}")
        text, pages, _ = pdf_text(pdf)
        expect(pages == len(want["methods"]), f"{deck.name}: {pages} pages")
        missing = [s for s in want["has"] if squeeze(s) not in text]
        expect(not missing, f"{deck.name}: text is searchable {missing or ''}".rstrip())
        present = [s for s in want["lacks"] if squeeze(s) in text]
        expect(not present, f"{deck.name}: text that must stay out is absent {present or ''}".rstrip())
        if "per_page" in want:
            got = [[s for s in want["has"] if squeeze(s) in page] for page in page_texts(pdf)]
            expect(got == want["per_page"], f"{deck.name}: each page holds only the svg text its slide shows {got}")


def start_powerpoint(client):
    return client.DispatchEx("PowerPoint.Application")


def stop_powerpoint(office):
    try:
        if not office.Visible and office.Presentations.Count == 0:
            office.Quit()
    except Exception:
        pass


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--font", default="", help="also test decks whose theme font is this CFF font")
    parser.add_argument("--keep", help="keep decks and PDFs in this directory")
    args = parser.parse_args()
    if sys.platform != "win32":
        print("SKIP needs Windows with PowerPoint")
        return
    try:
        import win32com.client

        office = start_powerpoint(win32com.client)
        stop_powerpoint(office)
    except Exception as error:
        print(f"SKIP PowerPoint is not available: {error}")
        return

    work = Path(args.keep).resolve() if args.keep else Path(tempfile.mkdtemp(prefix="pptx-pdf-test-"))
    decks, out = work / "decks", work / "out"
    out.mkdir(parents=True, exist_ok=True)
    try:
        subprocess.run(["uv", "run", "-q", str(HERE / "make_decks.py"), str(decks)], check=True, capture_output=True)
        if args.font:
            subprocess.run(["uv", "run", "-q", str(HERE / "make_decks.py"), str(decks), "--font", args.font, "--tag", "font"], check=True, capture_output=True)

        check_decks(decks, out, "")
        if args.font:
            check_decks(decks, out, "-font")

        plain, svg = decks / "plain.pptx", decks / "svg-body.pptx"
        code, _ = run("export", plain, "-o", out / "plain.pdf")
        expect(code == 1, "an existing PDF is not replaced without --overwrite")

        code, _ = run("export", plain, "-o", out / "hidden.pdf", "--include-hidden")
        text, pages, _ = pdf_text(out / "hidden.pdf")
        expect(code == 0 and pages == 8 and "HIDDENMARK" in text, "--include-hidden exports the hidden slide")

        _, _, ratio = pdf_text(out / "mixed.pdf")
        expect(abs(ratio - 4 / 3) < 0.005, "a 4:3 deck gives 4:3 pages")

        code, _ = run("export", svg, "-o", out / "forced-powerpoint.pdf", "--method", "powerpoint")
        expect(code == 2, "--method powerpoint reports the svg text it loses")
        code, _ = run("verify", svg, out / "forced-powerpoint.pdf")
        expect(code == 2, "verify rejects a PDF whose svg text is missing")
        code, _ = run("verify", svg, out / "svg-body.pdf")
        expect(code == 0, "verify accepts the overlay PDF")

        code, _ = run("export", svg, "-o", out / "forced-raster.pdf", "--method", "raster", "--report", out / "forced-raster.json")
        report = json.loads((out / "forced-raster.json").read_text(encoding="utf-8"))
        text, _, _ = pdf_text(out / "forced-raster.pdf")
        expect(code == 0 and methods(report) == "RRRRR" and squeeze("결제 worker") in text, "--method raster keeps the text in a hidden layer")
        vector, image = (out / "svg-body.pdf").stat().st_size, (out / "forced-raster.pdf").stat().st_size
        expect(vector < image, f"overlay ({vector} bytes) is smaller than raster ({image} bytes)")

        inherit = decks / "inherit.pptx"
        code, _ = run("export", inherit, "-o", out / "inherit-powerpoint.pdf", "--method", "powerpoint")
        expect(code == 2, "--method powerpoint reports the layout svg text it loses")
        code, _ = run("verify", inherit, out / "inherit-powerpoint.pdf")
        expect(code == 2, "verify rejects a PDF whose layout svg text is missing")
        code, _ = run("verify", inherit, out / "inherit.pdf")
        expect(code == 0, "verify accepts the PDF with the layout svg text added")
        import pymupdf

        with pymupdf.open(out / "inherit.pdf") as doc:
            hits = doc[0].search_for("MASTERMARK")
        logo = pymupdf.Rect(0.4 * 72, 6.5 * 72, 2.2 * 72, 6.98 * 72)
        expect(len(hits) == 1 and logo.contains(hits[0]), f"the added text sits on its svg picture {hits}")

        code, _ = run("export", decks / "mixed.pptx", "-o", out / "forced-overlay.pdf", "--method", "overlay")
        expect(code == 1, "--method overlay refuses a slide whose svg picture is covered")

        code, log = run("inspect", svg, "--json")
        info = json.loads(log)
        expect(code == 0 and info["slides"] == 5 and info["svg_pictures"] == 5 and info["svg_pictures_with_text"] == 4, "inspect counts slides and svg pictures")

        spaced = decks / "한글 이름 deck.pptx"
        shutil.copyfile(svg, spaced)
        code, _ = run("export", spaced)
        expect(code == 0 and spaced.with_suffix(".pdf").exists(), "a path with spaces and Korean works, and the PDF lands next to the deck")

        import win32file

        temp = work / "temp"
        temp.mkdir()
        locked = out / "locked.pdf"
        shutil.copyfile(out / "svg-body.pdf", locked)
        before = locked.read_bytes()
        handle = win32file.CreateFile(str(locked), win32file.GENERIC_READ, 0, None, win32file.OPEN_EXISTING, 0, None)
        try:
            code, log = run("export", svg, "-o", locked, "--overwrite", env={**os.environ, "TEMP": str(temp), "TMP": str(temp)})
        finally:
            handle.Close()
        left = [p.name for p in temp.iterdir() if p.name.startswith("pptx-pdf-")]
        expect(code == 1 and "cannot write" in log and locked.read_bytes() == before, "a PDF that a viewer holds open is reported, not half written")
        expect(not left, f"a failed export leaves no temporary folder {left or ''}".rstrip())

        office = start_powerpoint(win32com.client)
        try:
            held = office.Presentations.Open(str(plain), True, False, False)
            code, _ = run("export", svg, "-o", out / "while-open.pdf")
            try:
                still = held.Slides.Count == 8
            except Exception:
                still = False
            expect(code == 0 and still, "a PowerPoint that is already in use stays open")
            held.Close()
        finally:
            stop_powerpoint(office)
    finally:
        if not args.keep:
            shutil.rmtree(work, ignore_errors=True)
    print(f"\n{passed} checks passed")


if __name__ == "__main__":
    main()
