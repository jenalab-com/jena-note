#!/usr/bin/env python3
"""『문장 부호 해설』(국립국어원 2014)의 용례를 시험 목록으로 옮긴다.

사용: build_buho_corpus.py <pdftotext 결과> <목록.tsv>
해설 본문(「문장 부호」 해설 ~ 「문장 부호」 전문 앞)에서 `(12) 어제 오전에 보고서를 제출함.`처럼 번호가 붙은
해설 용례를 뽑는다. 모두 KEEP이다. 머리표가 붙은 규정 용례는 고시 부록과 같아 hangeul-matchumbeop.tsv에 이미 있다.
한 줄에 온전히 실린 예만 쓴다(줄이 꺾인 예, `한다./한다`처럼 두 표기를 한꺼번에 보인 예, 틀린 예 ×,
겹낫표가 깨진 줄은 뺀다). 규정이 문장 부호를 정한 것이라 낱말 표기를 고칠 일은 없고, 엔진이 부호 둘레와
바른 문장을 건드리지 않는지 보는 목록이다.
"""
import re
import sys

src = open(sys.argv[1], encoding="utf-8").read().split("\n")
start = next(i for i, line in enumerate(src) if line.strip() == "｢문장 부호｣ 해설" and i > 100)
end = next(i for i, line in enumerate(src) if line.strip() == "｢문장 부호｣ 전문" and i > start)
BULLET = ""
quotes = {"\U000F0854": "『", "\U000F0855": "』", "｢": "「", "｣": "」", "～": "~", "∼": "~"}
rows, seen = [], set()


def add(section, text):
    for old, new in quotes.items():
        text = text.replace(old, new)
    text = re.sub(r"\s{2,}", " ", text).strip()
    text = re.sub(r"^[ㄱㄴ]\. ", "", text)
    text = re.sub(r" \((평서문|청유문|명령문|의문문|감탄문)\)$", "", text)
    if "이해를돕기" in text:      # 원문의 띄어쓰기 잘못. 엔진이 고치는 것이 맞다.
        return
    if not re.search(r"[가-힣]{2}", text) or re.search(r"[-\U000F0000-\U000FFFFD×]|̇|/", text) or text in seen:
        return
    seen.add(text)
    rows.append((section, text))


section = "0"
for index in range(start, end):
    line = src[index]
    heading = re.match(r"^\s{1,4}(\d{1,2})\s{4,}\S+\(", line)
    if heading:
        section = heading.group(1)
    following = src[index + 1] if index + 1 < end else ""
    # 다음 줄이 더 깊이 들여 쓴 줄글이면 예가 꺾인 것이다.
    indent = len(line) - len(line.lstrip())
    wrapped = bool(following.strip()) and len(following) - len(following.lstrip()) > indent \
        and BULLET not in following and not re.match(r"^\s*(\(\d+\)|\[붙임|다만)", following)
    if BULLET in line:
        continue
    numbered = re.match(r"^\s{6,}\((\d{1,2})\) (.+)$", line)
    if numbered and not wrapped:
        add(section, numbered.group(2))

out = open(sys.argv[2], "w", encoding="utf-8")
out.write("항\t종류\t입력\t기대\t비고\n")
for section, text in rows:
    out.write(f"부호{section}\tKEEP\t{text}\t{text}\t\n")
print(len(rows), "rows", file=sys.stderr)
