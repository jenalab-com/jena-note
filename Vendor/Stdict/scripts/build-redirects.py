#!/usr/bin/env python3
"""표준국어대사전의 비표준어 안내(redirects.tsv)에서 교정 사전에 넣을 짝만 고른다.

사용: build-redirects.py <읽기.tsv> [저장소 루트]
  읽기.tsv: redirects.tsv의 각 줄 뒤에, 추가 사전 없는 Kiwi가 버릴 표기와 바른 표기를 어떻게 읽는지 붙인 것
            (readings.swift가 만든다: `꼴/품사/아는말(1|0)` …, 두 칸).
  출력: Sources/JenaNoteKit/Resources/Orthography/stdict-redirects.dict (`버릴표기\t바른표기/품사\t0`)
        Tests/JenaNoteKitTests/Orthography/stdict-redirects.tsv (짝마다 FIX 한 줄, 바른 표기 KEEP 한 줄)

고르는 기준 — 잘못 쓴 것으로 볼 수 있는 표기만 넣고, 작가가 고른 낱말은 건드리지 않는다.
  1. 명사·부사, 세 음절 이상. 용언은 활용형까지 맞춰야 해서 넣지 않는다. 두 음절은 다른 말과 겹치기 쉽다.
  2. 바른 표기와 자모가 둘 이하로 다르다(으례→으레, 미류나무→미루나무). 더 멀면 다른 낱말이다(묏밭→화전).
  3. Kiwi가 그 꼴을 이름으로 알거나(대부동, 돈부리), 아는 말들의 구로 읽으면(쓸물 = 쓰- + -ㄹ + 물) 넣지 않는다.
     아는 명사에 새말을 잘 만드는 접미사가 붙은 꼴도 넣지 않는다. 사전의 그 표제어와 다른 말일 수 있다
     (수립자: 사전은 「수입자(水粒子)」의 비표준어로 싣지만 「수립(樹立) + -자」로도 읽힌다. 호남성: 후난성 / 호남 + -성).
  4. 규정 사전(*.dict)이 이미 다루는 표기, 규정이 바른 표기로 든 꼴은 넣지 않는다.
  5. 바른 표기는 Kiwi가 아는 낱말이어야 한다. 모르는 말을 새로 등록하면 통계가 없어 오타 교정이 그리로 쏠린다.
"""
import glob
import os
import sys

root = sys.argv[2] if len(sys.argv) > 2 else os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "..")
output = os.path.join(root, "Sources/JenaNoteKit/Resources/Orthography")
INITIALS, VOWELS = "ㄱㄲㄴㄷㄸㄹㅁㅂㅃㅅㅆㅇㅈㅉㅊㅋㅌㅍㅎ", "ㅏㅐㅑㅒㅓㅔㅕㅖㅗㅘㅙㅚㅛㅜㅝㅞㅟㅠㅡㅢㅣ"
FINALS = [""] + list("ㄱㄲㄳㄴㄵㄶㄷㄹㄺㄻㄼㄽㄾㄿㅀㅁㅂㅄㅅㅆㅇㅈㅊㅋㅌㅍㅎ")
TAGS = {"명사": "NNG", "부사": "MAG"}
PRODUCTIVE = set("자 성 적 화 가 인 권 계 론 학 식 형 용 급 별 상 들 님".split())
# 다른 뜻으로도 쓰는 표기.
EXCLUDED = {"카추샤": "사전은 「카투사」의 비표준어로 싣지만 러시아 노래·로켓 이름(카튜샤)으로도 쓴다"}


def letters(word):
    out = []
    for syllable in word:
        code = ord(syllable) - 0xAC00
        out += [INITIALS[code // 588], VOWELS[code % 588 // 28]] + ([FINALS[code % 28]] if code % 28 else [])
    return out


def distance(a, b):
    a, b = letters(a), letters(b)
    row = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        new = [i]
        for j, y in enumerate(b, 1):
            new.append(min(row[j] + 1, new[-1] + 1, row[j - 1] + (x != y)))
        row = new
    return row[-1]


taken = set()
for path in glob.glob(os.path.join(output, "*.dict")):
    if os.path.basename(path).startswith("stdict-"):
        continue
    for line in open(path, encoding="utf-8"):
        cells = line.rstrip("\n").split("\t")
        if len(cells) >= 2 and not line.startswith("#"):
            taken.add(cells[0])
            taken.add(cells[1].split("/")[0])

kept, dropped = [], {"품사·길이": 0, "먼 표기": 0, "이름·구로 읽힘": 0, "규정 사전": 0, "모르는 바른 표기": 0}
for line in open(sys.argv[1], encoding="utf-8"):
    form, target, part, reading, known = line.rstrip("\n").split("\t")
    if part not in TAGS or len(form) < 3:
        dropped["품사·길이"] += 1
        continue
    if distance(form, target) > 2:
        dropped["먼 표기"] += 1
        continue
    tokens = [token.rsplit("/", 2) for token in reading.split(" ")]
    name = len(tokens) == 1 and tokens[0][1] == "NNP" and tokens[0][2] == "1"
    phrase = all(token[2] == "1" for token in tokens) and any(
        not (token[1].startswith("N") or token[1] in ("XSN", "XPN", "MAG", "MM", "XR")) for token in tokens)
    coined = all(token[2] == "1" for token in tokens) and len(tokens) > 1 and tokens[-1][1] == "XSN" and tokens[-1][0] in PRODUCTIVE
    if name or phrase or coined or form in EXCLUDED:
        dropped["이름·구로 읽힘"] += 1
        continue
    if form in taken or target in taken:
        dropped["규정 사전"] += 1
        continue
    # 바른 표기를 Kiwi가 한 낱말로 읽어야 한다.
    words = [token.rsplit("/", 2) for token in known.split(" ")]
    if not (len(words) == 1 and words[0][2] == "1" and words[0][1] in ("NNG", "MAG", "NNP", "NNB")):
        dropped["모르는 바른 표기"] += 1
        continue
    kept.append((form, target, words[0][1] if words[0][1] != "NNP" else TAGS[part]))

with open(os.path.join(output, "stdict-redirects.dict"), "w", encoding="utf-8") as file:
    file.write("# 표준국어대사전이 비표준어로 안내하는 표기 가운데 바른 표기와 자모 둘 이하로 다른 명사·부사.\n")
    file.write("# 손으로 고치지 않는다: Vendor/Stdict/scripts/build-redirects.py 가 만든다.\n")
    for form, target, tag in sorted(kept):
        file.write(f"{form}\t{target}/{tag}\t0\n")
with open(os.path.join(root, "Tests/JenaNoteKitTests/Orthography/stdict-redirects.tsv"), "w", encoding="utf-8") as file:
    file.write("항\t종류\t입력\t기대\t비고\n")
    for form, target, tag in sorted(kept):
        file.write(f"대사전\tFIX\t{form}\t{target}\t\n대사전\tKEEP\t{target}\t{target}\t\n")
print(f"넣음 {len(kept):,}  뺌 {dropped}")
