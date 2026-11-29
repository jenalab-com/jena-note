# 표준국어대사전 낱말 목록

교정 엔진이 「이 꼴이 낱말인가」를 물어볼 때 쓰는 목록이다. 국립국어원 표준국어대사전의 내려받기 자료(2026-11-06 판, JSON)에서
표제어만 뽑았고, 뜻풀이·발음·예문은 앱에 넣지 않는다. 원본(약 790MB)은 저장소에 두지 않는다.

- 출처: 국립국어원 표준국어대사전 누리집(<https://kdict.korean.go.kr/standard/main/main.do>)의 「사전 내려받기」 전체 내려받기, JSON.
  자료 기준일 2026-11-06, 436,588항목. 2026-11-28까지는 2019-06-25 판 보관본(<https://github.com/spellcheck-ko/korean-dict-nikl-stdict>, XML)을 썼다.
- 라이선스: **CC BY-SA 2.0 KR** — 출처를 밝히고, 고쳐 만든 것도 같은 조건으로 배포한다. 뽑아 만든 목록 파일들이 그 대상이며
  앱 번들의 고지는 `Sources/JenaNoteKit/Resources/ThirdParty/Stdict/README.txt`에 있다.

## 만든 파일

| 파일 | 내용 | 크기 |
|---|---|---|
| `Resources/Orthography/stdict-words.txt` | 한 낱말인 표제어 281,547개 | 3.0MB |
| `Resources/Orthography/stdict-phrases.txt` | 띄어 쓰되 붙여도 되는 구(표제어의 `^`) 62,578개, 붙인 꼴 | 0.9MB |
| `Resources/Orthography/stdict-loanwords.txt` | 어종이 외래어인 낱말 18,754개 | 0.2MB |
| `Resources/Orthography/stdict-adverbs.txt` | 부사인 뜻이 있는 낱말 10,607개 | 0.1MB |
| `Resources/Orthography/stdict-redirects.dict` | 비표준어 안내 가운데 고른 「버릴 표기 → 바른 표기」 572짝 | 15KB |
| `Vendor/Stdict/redirects.tsv` | 비표준어 안내 전체 6,801짝(고르기 전) | 0.2MB |

목록은 UTF-8 바이트 순으로 정렬한 텍스트다. 앱은 파일을 메모리에 비춰(mmap) 놓고 이분 탐색하므로
읽어 들이는 시간과 메모리가 들지 않는다(`StandardDictionary.swift`).

## 다시 만들기

```bash
# 1. 누리집에서 「사전 내려받기」로 전체를 JSON으로 받아 푼다. 저장소 안이라면 docs/표준국어대사전_JSON_<날짜>/ 에 둔다(.gitignore 대상).
#    옛 XML 보관본도 같은 스크립트로 읽는다.
# 2. 낱말 목록과 비표준어 안내를 뽑는다.
python3 -I Vendor/Stdict/scripts/build-stdict.py <내려받은 폴더> "$PWD"
# 3. 안내의 두 표기를 추가 사전 없는 Kiwi가 어떻게 읽는지 붙인다.
H=Vendor/Kiwi/Kiwi.xcframework/macos-arm64_x86_64
xcrun swiftc -O -parse-as-library Vendor/Stdict/scripts/readings.swift -I $H/Headers -L $H -lkiwi -lc++ -o /tmp/readings
tail -n +2 Vendor/Stdict/redirects.tsv | /tmp/readings Sources/JenaNoteKit/Resources/KiwiModel > /tmp/r1.tsv
cut -f2 /tmp/r1.tsv | /tmp/readings Sources/JenaNoteKit/Resources/KiwiModel | cut -f2 > /tmp/r2.txt
paste /tmp/r1.tsv /tmp/r2.txt > /tmp/readings.tsv
# 4. 교정 사전에 넣을 짝을 고른다(기준은 스크립트 머리말).
python3 Vendor/Stdict/scripts/build-redirects.py /tmp/readings.tsv "$PWD"
```

## 시험 자료

- `Tests/JenaNoteKitTests/Orthography/stdict-redirects.tsv` — 고른 짝마다 고치는지(FIX), 바른 표기는 두는지(KEEP).
- `Tests/JenaNoteKitTests/Orthography/stdict-examples.tsv` — 대사전 예문 3,055개. 드문 낱말이 든 바른 문장을 그대로 두는지 본다.
  **출전이 없는 예문만** 넣는다. 국립국어원 저작권 안내에 따르면 출전이 있는 용례(소설 등에서 옮긴 문장)는 원저작자에게
  저작권이 있어 CC BY-SA 대상이 아니다. 전체 예문으로 재는 방법은 `test/맞춤법규정_2026-11-26/README.md`에 있다(측정은 로컬에서만 한다).
- `Tests/JenaNoteKitTests/Orthography/stdict-additions.tsv` — 2019년 판 뒤에 오른 낱말 가운데 옛 목록으로는 쪼개자고 하던 45줄(`안개등`, `사제간`).

## 판을 바꿀 때

새 판을 받으면 위 순서로 다시 만들고, 바꾸기 전 목록과 나란히 잰다(`test/맞춤법규정_2026-11-26/README.md`의 「2026년 판」 항목).
2019 → 2026: 낱말 +2,247 −209, 비표준어 안내 +64 −12. 규정 목록·예문·산문의 결과는 한 줄도 달라지지 않았고,
새로 오른 낱말로 만든 6,741줄에서 옛 목록은 45줄을 잘못 고치자고 했다(새 목록 0줄).
