---
name: pptx-export-pdf
description: >-
  Export a PowerPoint deck (.pptx) to a PDF that stays sharp when zoomed, keeps
  its text searchable, and stays small. PowerPoint's own PDF export turns SVG
  pictures into blurry images or broken shapes and drops their text; this skill
  keeps PowerPoint's page where it is right, lays browser-rendered vector SVG
  over it where it is wrong, falls back to a high-resolution image with a
  hidden text layer, and checks the text and the look of every page against
  its slide. Needs Windows with Microsoft PowerPoint and uv, plus Chrome or
  Edge when the deck holds SVG pictures. Trigger on "export this deck to PDF",
  "pptx to pdf", "make a searchable PDF of the slides", "the PDF from
  PowerPoint is blurry", "the PDF is too big", and on the Korean phrasings
  "PPT를 PDF로 내보내줘", "pptx를 PDF로 변환해줘", "발표 자료 PDF로 뽑아줘",
  "고해상도 PDF", "검색 가능한 PDF", "PDF에서 그림이 흐려", "PDF에서 글자가 깨져",
  "PDF 용량이 너무 커". Route elsewhere: creating or editing slides, OCR of a
  scanned PDF, merging or splitting PDFs, converting Word or Excel files.
license: MIT
compatibility: >-
  Requires Windows with desktop Microsoft PowerPoint and uv. Decks with SVG
  pictures also need Chrome or Edge. Works on a temporary copy and never
  changes the deck. Uses the network only when uv fetches the Python packages
  on the first run.
metadata:
  kind: workflow
  language: ko
  group: office
  summary: pptx를 확대해도 선명하고 글자가 검색되는 작은 PDF로 내보내고, 쪽마다 슬라이드와 대조하는 스크립트
  tags:
    - pptx
    - pdf
    - powerpoint
    - svg
    - export
---

# pptx를 검색 가능한 고해상도 PDF로 내보내기

PowerPoint의 PDF 저장은 SVG 그림을 흐린 그림이나 깨진 도형으로 바꾸고 그 안의 글자를 뺀다.
이 skill은 슬라이드마다 알맞은 방식을 골라 PDF를 만들고, 쪽마다 글자와 화면을 슬라이드와 대조한다.

## 1. 스킬 위치 확인

`SKILL_DIR`은 이 `SKILL.md`가 있는 디렉터리다. 설치 방식마다 경로가 다르므로 실제 경로를 확인해서 넣는다.
흔한 위치는 `~/.claude/skills/`, `.claude/skills/`, `.agents/skills/`, 플러그인 아래 `skills/`다.

```bash
SKILL_DIR="/path/to/pptx-export-pdf"
```

스크립트는 `uv run`으로 실행한다. 필요한 Python 패키지는 스크립트 머리의 inline metadata에 있어 따로 설치하지 않는다.

## 2. 덱 확인

```bash
uv run "$SKILL_DIR/scripts/pptx_pdf.py" inspect deck.pptx
```

PowerPoint를 열지 않고 슬라이드 수, 숨긴 슬라이드, SVG 그림 수, 글꼴을 출력한다.

| 글꼴 상태 | 의미 | 후속 작업 |
| --- | --- | --- |
| `truetype` | PDF에 글자로 들어감 | 없음 |
| `cff` | OTF 글꼴. PowerPoint가 글리프를 윤곽선으로 그리고 보이지 않는 글자를 얹음. 선명하고 검색됨 | 없음 |
| `missing` | 이 PC에 없는 글꼴. PowerPoint가 다른 글꼴로 바꿔 그림 | 글꼴을 설치하거나, 바뀐 글꼴로 진행할지 사용자에게 확인 |
| `restricted` | 포함이 제한된 글꼴. `cff`와 같은 방식으로 그려짐 | 없음 |

## 3. 내보내기

```bash
uv run "$SKILL_DIR/scripts/pptx_pdf.py" export deck.pptx -o deck.pdf
```

`-o`를 생략하면 덱과 같은 폴더에 같은 이름의 `.pdf`로 쓴다. PDF가 이미 있으면 멈추므로, 사용자가 바꾸라고 한 파일일 때만 `--overwrite`를 붙인다.
PowerPoint가 덱의 임시 사본을 열어 작업하므로 원본 덱은 바뀌지 않는다. 이미 열려 있는 PowerPoint는 닫지 않는다.

| 옵션 | 설명 |
| --- | --- |
| `-o PATH` | PDF 경로 |
| `--overwrite` | 이미 있는 PDF를 바꿈 |
| `--include-hidden` | 숨긴 슬라이드도 내보냄. 기본은 제외 |
| `--method auto\|powerpoint\|overlay\|raster` | 기본 `auto`는 슬라이드마다 방식을 고름. 나머지는 모든 슬라이드에 한 방식을 강제 |
| `--width N` | `raster` 쪽의 그림 폭(px). 기본 2880 |
| `--browser PATH` | Chrome이나 Edge의 경로. 기본은 설치된 것을 찾음. 환경 변수 `PPTX_PDF_BROWSER`도 같음 |
| `--report PATH` | 쪽별 결과를 JSON으로 기록 |
| `--keep-work DIR` | 중간 파일을 남김. 문제를 조사할 때만 사용 |

## 4. 결과 읽기

```text
slide page  method      text visual  note
    1    1  overlay     1.00   0.03
    2    2  raster      1.00   0.03  svg picture is rotated; image stored as png
    3    3  powerpoint  1.00   0.02  added hidden text for 1 line(s) PowerPoint left out
wrote deck.pdf: 3 pages, 0.35 MiB (powerpoint 1, overlay 1, raster 1)
```

| 방식 | 쪽의 내용 | 고르는 조건 |
| --- | --- | --- |
| `powerpoint` | PowerPoint가 저장한 쪽 그대로 | 슬라이드에 SVG 그림이 없음 |
| `overlay` | SVG 그림을 숨기고 저장한 쪽 위에, 브라우저가 vector로 그린 SVG를 같은 자리에 얹음 | SVG 그림이 있고 그대로 얹어도 슬라이드와 같음 |
| `raster` | 고해상도 그림 한 장과 보이지 않는 글자 층 | SVG 그림 위에 다른 도형이 겹침, SVG 그림에 회전, 뒤집기, 효과, 외곽선, 색 변경이 있음, PowerPoint가 layout의 SVG 그림을 흐리게 그림, PowerPoint가 저장한 쪽이 슬라이드와 다름 |

| 열 | 의미 | 통과 기준 |
| --- | --- | --- |
| `text` | 슬라이드의 글자 가운데 그 쪽에서 추출되는 비율 | 0.97 이상 |
| `visual` | PowerPoint가 그린 슬라이드와 쪽을 구역별로 견준 차이의 최댓값 | 0.12 이하. 전체 평균 0.02 이하도 함께 확인 |
| `note` | 방식을 고른 사유, 보충한 글자, `CHECK` | `CHECK`가 없음 |

| 종료 코드 | 의미 | 후속 작업 |
| --- | --- | --- |
| 0 | 모든 쪽이 통과 | PDF 경로, 쪽 수, 용량을 보고 |
| 1 | 내보내지 못함 | `error:` 줄의 사유대로 처리 |
| 2 | PDF는 썼지만 `CHECK`가 붙은 쪽이 있음 | 아래 표대로 처리 |

`CHECK`가 붙은 쪽은 통과한 것으로 보고하지 않는다. 그 쪽을 그림으로 뽑아 슬라이드와 나란히 보고 판단한다.

| `CHECK` | 흔한 원인 | 처리 |
| --- | --- | --- |
| `text is missing` | `--method powerpoint`로 SVG의 글자가 빠짐, 글꼴이 글자를 다른 코드로 내보냄, layout이나 master의 SVG 그림이 group에 들었거나 회전함 | `auto`로 다시 실행. 그래도 남으면 그 쪽의 빠진 글자를 사용자에게 알림 |
| `looks different from the slide` | SVG의 글꼴이 PC에 없거나 그 글꼴에 없는 글자가 있어 브라우저와 PowerPoint가 서로 다른 글꼴로 그림 | `inspect`에서 `missing`인 글꼴을 설치하고 다시 실행. 그래도 남으면 두 그림을 사용자에게 보여 줌 |

`warning:` 줄은 없는 글꼴처럼 결과 전체에 영향을 주는 사항이다. 보고에 포함한다.

## 5. 이미 있는 PDF 확인

```bash
uv run "$SKILL_DIR/scripts/pptx_pdf.py" verify deck.pptx deck.pdf
```

다른 방법으로 만든 PDF를 덱과 대조해 같은 표를 출력한다. 쪽 수가 덱과 맞지 않으면 멈춘다.

## 한계

| 항목 | 내용 |
| --- | --- |
| 실행 환경 | Windows와 데스크톱 PowerPoint 필요. macOS, Linux, 웹용 PowerPoint, LibreOffice는 지원하지 않음 |
| 파일 형식 | `.pptx`, `.pptm`, `.ppsx`. `.ppt`는 PowerPoint에서 `.pptx`로 저장한 뒤 사용 |
| 움직이는 요소 | 애니메이션, 전환, 동영상, 발표자 노트는 PDF에 없음 |
| 한글 띄어쓰기 | PowerPoint는 낱말 사이에 공백 글자를 넣지 않음. Chrome과 Edge의 뷰어가 쓰는 PDFium은 띄어 쓴 구절을 찾지만, 글자를 추출하는 도구에 따라 낱말이 붙어 나옴 |
| `raster` 쪽의 글자 | 줄 단위로 자리를 맞춘 보이지 않는 글자. 검색과 복사는 되지만 선택 영역이 글자와 조금 어긋남 |
| layout과 master의 SVG 그림 | vector로 얹지 않음. PowerPoint가 그린 그림에 보이지 않는 글자를 보충하고, 그림이 흐리면 그 쪽을 `raster`로 만듦. group에 들었거나 회전한 그림은 글자를 보충하지 못함 |
| 숨긴 내용 | 숨긴 슬라이드, 숨긴 도형, 숨긴 group 안의 도형, 슬라이드나 layout이 숨긴 layout과 master의 도형은 PDF에 넣지 않음 |
| SVG 글자의 대체 글꼴 | SVG의 글꼴에 없는 글자는 브라우저가 SVG의 `font-family` 순서대로, PowerPoint는 자체 규칙으로 다른 글꼴을 고름. 차이가 작으면 `CHECK`가 붙지 않음 |
| SVG 안의 script와 외부 주소 | 브라우저가 실행하거나 불러오지 않음 |
| 소요 시간 | 60장 안팎의 덱에 30초 정도. 모든 쪽을 `raster`로 강제하면 3배 정도 |
