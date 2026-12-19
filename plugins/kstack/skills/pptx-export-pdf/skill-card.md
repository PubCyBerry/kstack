# Skill Card: `pptx-export-pdf`

## Description

PowerPoint 덱(`.pptx`)을 확대해도 선명하고 글자가 검색되는 작은 PDF로 내보냅니다.
PowerPoint의 PDF 저장은 SVG 그림을 흐린 그림이나 깨진 도형으로 바꾸고 그 안의 글자를 뺍니다.
이 skill은 슬라이드마다 PowerPoint가 저장한 쪽, 브라우저가 vector로 그린 SVG를 얹은 쪽, 고해상도 그림에 보이지 않는 글자 층을 얹은 쪽 가운데 하나를 고르고, 쪽마다 글자와 화면을 슬라이드와 대조합니다.

The skill's own code is under the MIT license. PyMuPDF, which the script downloads and runs, is AGPL-3.0: check its terms before redistributing the script inside a product.

## Owner

PubCyBerry <https://github.com/pubcyberry>

## License / Terms of Use

MIT.

## Use Case

회의 자료나 발표 자료를 PDF로 배포하는 사람과 에이전트. SVG 도표가 많은 덱에서 효과가 큼

## Deployment Geography

Global.

## Requirements / Dependencies

| 단계 | 필요한 것 |
| --- | --- |
| 덱 확인 (`inspect`) | uv. Windows가 아니면 글꼴 설치 여부는 판정하지 않음 |
| 내보내기 (`export`), 확인 (`verify`) | Windows, 데스크톱 Microsoft PowerPoint, uv |
| SVG 그림이 있는 덱 | Chrome 또는 Edge |
| Python 패키지 | pymupdf(AGPL-3.0), img2pdf(LGPL-3.0), pillow, numpy, fonttools, pywin32. 스크립트의 inline metadata를 읽고 uv가 설치 |

- **Requires API key or external credential:** No
- **Credential type(s):** None

## Known Risks and Mitigations

| Risk | Mitigation |
| --- | --- |
| 원본 덱 변경 | 임시 폴더의 사본을 읽기 전용으로 열어 작업. 원본은 읽기만 함 |
| 기존 PDF 덮어쓰기 | 출력 파일이 있으면 중단. `--overwrite`를 명시할 때만 바꿈 |
| 사용자가 쓰던 PowerPoint 종료 | 별도 인스턴스를 띄움. 창이 보이거나 다른 문서가 열려 있으면 종료하지 않음 |
| 덱의 매크로 실행 | 자동화 보안을 매크로 사용 안 함으로 두고 열고, 끝나면 원래 값으로 되돌림 |
| SVG 안의 script 실행과 외부 요청 | 브라우저가 SVG를 sandbox iframe에서 열어 script를 막고, 죽은 proxy와 DNS 차단으로 네트워크를 막음. 자동 테스트가 script가 든 SVG로 확인 |
| 슬라이드에서 숨긴 내용이 PDF에 드러남 | 숨긴 도형과 숨긴 group 안의 도형, 슬라이드나 layout이 숨긴 layout과 master의 그림은 얹지 않고 글자도 보충하지 않음. 자동 테스트가 확인 |
| 결과가 슬라이드와 다른데 모르고 배포 | 저장한 PDF를 다시 열어 쪽마다 글자와 화면을 대조. 기준을 넘으면 `CHECK`를 붙이고 종료 코드 2 |
| 없는 글꼴 때문에 다른 글꼴로 그려짐 | `inspect`와 `export`가 `missing` 글꼴을 경고로 출력 |
| 사내 자료가 외부로 나감 | 변환은 모두 로컬에서 수행. 네트워크는 uv가 패키지를 처음 받을 때만 사용 |

## References

- [Agent Skills specification](https://agentskills.io/specification)
- [Presentation.ExportAsFixedFormat (PowerPoint)](https://learn.microsoft.com/office/vba/api/powerpoint.presentation.exportasfixedformat)
- [PyMuPDF documentation](https://pymupdf.readthedocs.io/)
- [uv: running scripts with inline metadata](https://docs.astral.sh/uv/guides/scripts/)

## Skill Output

- **Output type(s):** PDF 파일, 터미널 보고, 선택 사항인 JSON 보고서
- **Output format:** 슬라이드마다 `slide page method text visual note` 한 줄, 마지막에 쪽 수와 용량
- **Side effects:** 출력 PDF와 `--report`, `--keep-work`로 지정한 경로에만 기록. 임시 폴더는 끝나면 삭제

## Evaluation

- **Task set:** [`evals/evals.json`](evals/evals.json): positive와 negative 발동 케이스
- **Automated tests:** [`tests/run_tests.py`](tests/run_tests.py): [`tests/make_decks.py`](tests/make_decks.py)가 만든 덱(도형과 표와 차트, 본문이 SVG인 슬라이드, 4:3과 SVG 위에 겹친 도형, 잘리거나 회전하거나 겹치거나 group에 들거나 script가 들거나 숨긴 group에 든 SVG, layout의 큰 SVG와 작은 SVG, master와 layout의 글자가 든 SVG)을 내보내 방식, 쪽 수, 글자 검색, 숨긴 내용 제외를 확인하고, 옵션과 `verify`, `inspect`의 동작을 확인. Windows와 PowerPoint가 필요해 CI에서는 실행하지 않음
- **Live agent benchmark:** 미실행. 성능 수치 인용 없음

## Skill Version

소스 커밋 SHA로 추적합니다(`git log -1 --format=%h -- skills/pptx-export-pdf`).
