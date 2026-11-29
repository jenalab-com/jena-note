#!/usr/bin/env python3
"""표준국어대사전 내려받기 자료(JSON 또는 옛 XML)의 예문을 KEEP 목록으로 뽑는다(오탐 측정용).

사용: build_examples_corpus.py <내려받은 폴더> <출력.tsv> [몇 번째마다] [--unattributed]

출전이 있는 예문(소설 등에서 옮긴 문장)은 원저작자에게 저작권이 있다(국립국어원 저작권 안내). 비고 칸에 「출전」이라고
적어 둔다. 전체 목록은 로컬 측정에만 쓰고, 저장소에 넣는 시험 목록(stdict-examples.tsv)은 --unattributed 로 만든다.
"""
import glob
import json
import os
import re
import sys

arguments = [a for a in sys.argv[1:] if not a.startswith("--")]
step = int(arguments[2]) if len(arguments) > 2 else 1
unattributed = "--unattributed" in sys.argv


def examples(folder):
    paths = sorted(glob.glob(os.path.join(folder, "*.json")))
    for path in paths:
        for item in json.load(open(path, encoding="utf-8"))["channel"]["item"]:
            for part in item["word_info"].get("pos_info", []):
                for pattern in part.get("comm_pattern_info", []):
                    for sense in pattern.get("sense_info", []):
                        for example in sense.get("example_info", []):
                            yield example.get("example", ""), bool(example.get("source"))
    if paths:
        return
    for path in sorted(glob.glob(os.path.join(folder, "*.xml"))):
        for info in re.findall(r"<example_info>(.*?)</example_info>", open(path, encoding="utf-8").read(), re.S):
            match = re.search(r"<example>(?:<!\[CDATA\[)?(.*?)(?:\]\]>)?</example>", info, re.S)
            if match:
                raw = re.sub(r"<[^>]+>", "", match.group(1))
                yield re.sub(r"\s*≪.*$", "", raw), "≪" in raw or "<source>" in info


seen, rows = set(), []
for text, sourced in examples(arguments[0]):
    text = re.sub(r"\s+", " ", re.sub(r"<[^>]+>", "", text)).strip()
    if len(text) < 8 or "\t" in text or not re.search(r"[가-힣]", text) or text in seen:
        continue
    seen.add(text)
    if not (unattributed and sourced):
        rows.append((text, sourced))
with open(arguments[1], "w", encoding="utf-8") as out:
    out.write("항\t종류\t입력\t기대\t비고\n")
    for text, sourced in rows[::step]:
        out.write(f"예문\tKEEP\t{text}\t{text}\t{'출전' if sourced else ''}\n")
print(len(rows), "예문 가운데", len(rows[::step]), "(출전 없는 것만)" if unattributed else f"(출전 있는 것 {sum(s for _, s in rows):,})")
