---
name: write-document
description: >-
  Write or revise a document that people read, following rules and examples
  collected from the user's own feedback and grouped by document type.
  Available type: research-report, for the results of an optimization,
  performance, experiment, or research task. The output is a single HTML file
  unless the user names another format. Use it also from inside another skill
  that writes a report. Trigger on "write a report", "write up the results",
  "document this for people", and on the Korean phrasings "보고서 작성해줘",
  "연구 결과 정리해줘", "최적화 결과 보고서로 만들어줘", "이 문서 다듬어줘". Not for
  code comments, commit messages, pull request bodies, or instructions for
  agents.
license: MIT
metadata:
  kind: guideline
  language: ko
  group: writing
  summary: 사람이 읽는 문서의 규칙과 예제를 문서 유형별로 모은 지침
  tags:
    - document
    - report
    - writing
---

# write-document

사람이 읽는 문서를 작성할 때 지킬 규칙과 예제를 문서 유형별로 모은 skill이다.

## 문서 유형

작성할 문서에 해당하는 유형의 문서를 읽고 그 규칙과 예제를 따른다.

| 유형 | 해당하는 문서 | 규칙과 예제 |
| --- | --- | --- |
| `research-report` | 최적화, 성능 개선, 실험, 조사 연구를 맡긴 결과 보고서 | `references/research-report.md` |

해당하는 유형이 없으면 아래의 공통 원칙만 적용하고, 맞는 유형이 없었다고 사용자에게 알린다.

## 공통 원칙

- 형식을 따로 지정하지 않으면 HTML 파일 하나로 작성한다.
- 가독성은 쉬운 단어가 아니라 읽기 쉬운 구성을 뜻한다. 내용을 정확히 설명하는 전문 용어는 그대로 쓴다.
- 레이아웃은 자유롭게 정한다. 지켜야 하는 것은 유형별 규칙이다.

## 작성 순서

1. 유형에 견본이 있으면 브라우저로 캡처해 완성도의 기준을 직접 확인한다. 그다음 문서의 구성과 레이아웃을 정하고, 섹션마다 무엇을 그림, 움직임, 조작으로 보여 줄지 정한다.
2. 정한 구성에 맞춰 내용을 채운다.
3. 데스크톱(1440px)과 모바일(390px) 폭으로 화면을 캡처해 직접 보고, 규칙마다 지켰는지 확인한다. 어긋난 부분이 없을 때까지 고친다.

## 규칙 추가

사용자가 새로운 피드백을 주면 해당하는 유형의 문서에 추가할 규칙과 예제를 제안하고, 승인받은 뒤 추가한다. 새로운 유형은 사용자가 요청할 때만 `references/<유형>.md`로 만들고 위의 표에 추가한다.
