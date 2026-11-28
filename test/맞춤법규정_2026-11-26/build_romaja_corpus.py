#!/usr/bin/env python3
"""국어의 로마자 표기법(문화체육관광부 고시 제2014-42호)의 용례를 시험 목록으로 옮긴다.

사용: build_romaja_corpus.py <pdftotext 결과> <목록.tsv>
한글을 로마자로 옮기는 규정이라 한글 교정에 적용할 조항은 없다. 용례의 한글 표기(지명·인명·문화재명)를
바른 표기로 두는지 보는 데만 쓴다. `구미 Gumi`처럼 한글 뒤에 로마자가 오는 짝에서 한글 쪽을 뽑는다.
"""
import re
import sys

rows, seen = [], set()
for line in open(sys.argv[1], encoding="utf-8"):
    for match in re.finditer(r"([가-힣]+(?: [0-9]*[가-힣]+)*)(?:\[[^\]]*\])?\s+[A-Za-z][A-Za-z'\-]*", line):
        text = match.group(1)
        if len(text) >= 2 and "소리" not in text and text not in seen:
            seen.add(text)
            rows.append(text)
out = open(sys.argv[2], "w", encoding="utf-8")
out.write("항\t종류\t입력\t기대\t비고\n")
for text in rows:
    out.write(f"로\tKEEP\t{text}\t{text}\t\n")
print(len(rows), "rows", file=sys.stderr)
