#!/usr/bin/env python3
"""표준국어대사전 XML의 예문을 KEEP 목록으로 뽑는다(오탐 측정용). 사용: stdict_examples.py <XML 폴더> <출력.tsv> [몇 번째마다]"""
import glob, os, re, sys
step = int(sys.argv[3]) if len(sys.argv) > 3 else 1
seen, rows = set(), []
for path in sorted(glob.glob(os.path.join(sys.argv[1], "*.xml"))):
    for text in re.findall(r"<example>(?:<!\[CDATA\[)?(.*?)(?:\]\]>)?</example>", open(path, encoding="utf-8").read(), re.S):
        text = re.sub(r"<[^>]+>", "", text)
        text = re.sub(r"\s*≪.*$", "", text).strip()   # 출전 표시는 뗀다
        text = re.sub(r"\s+", " ", text)
        if len(text) < 8 or "\t" in text or not re.search(r"[가-힣]", text) or text in seen:
            continue
        seen.add(text)
        rows.append(text)
with open(sys.argv[2], "w", encoding="utf-8") as out:
    out.write("항\t종류\t입력\t기대\t비고\n")
    for text in rows[::step]:
        out.write(f"예문\tKEEP\t{text}\t{text}\t\n")
print(len(rows), "예문 가운데", len(rows[::step]))
