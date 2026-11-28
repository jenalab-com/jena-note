#!/usr/bin/env python3
"""국립국어원 해설 본문에서 「바르게 쓴 글」 시험 목록을 만든다(오탐률 측정용).

입력: `pdftotext -layout`으로 뽑은 해설 텍스트들. 출력: prose.tsv (모두 KEEP).
표·예시 줄(여러 칸, 기호 ×○→)은 빼고 줄글만 쓴다. PDF 줄바꿈이 낱말 가운데를 자를 수 있어
줄의 첫 어절과 끝 어절은 버린다. 본문이 인용한 틀린 표기(‘몇일’, ‘히망’)가 섞여 있으므로
0이 될 수는 없고, 정책 사이의 차이를 보는 데 쓴다. 원문을 옮긴 것이라 저장소에는 넣지 않는다.
"""
import re
import sys

out = open(sys.argv[-1], "w", encoding="utf-8")
out.write("항\t종류\t입력\t기대\n")
count = 0
for path in sys.argv[1:-1]:
    for line in open(path, encoding="utf-8"):
        line = line.strip()
        if re.search(r"[\U000F0000-\U000FFFFD×○→]|\s{2,}", line):
            continue
        words = line.split(" ")
        if len(words) < 8:
            continue
        text = " ".join(words[1:-1])
        if len(re.findall("[가-힣]", text)) < 0.7 * len(text.replace(" ", "")):
            continue
        out.write(f"해설\tKEEP\t{text}\t{text}\n")
        count += 1
print(count, "lines", file=sys.stderr)
