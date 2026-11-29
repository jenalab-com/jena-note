#!/usr/bin/env python3
"""표준국어대사전 내려받기 자료에서 교정에 쓰는 것만 뽑는다. 뜻풀이·예문·발음은 옮기지 않는다.

사용: build-stdict.py <내려받은 폴더(JSON 또는 옛 XML)> [저장소 루트]
  Sources/JenaNoteKit/Resources/Orthography/stdict-words.txt    바른 낱말(단위가 「단어」인 표제어), 한 줄에 하나
  Sources/JenaNoteKit/Resources/Orthography/stdict-phrases.txt  띄어 쓰되 붙여 써도 되는 구(표제어의 `^`), 붙인 꼴로
  Sources/JenaNoteKit/Resources/Orthography/stdict-loanwords.txt  그 가운데 어종이 「외래어」인 낱말
  Sources/JenaNoteKit/Resources/Orthography/stdict-adverbs.txt  그 가운데 품사가 「부사」인 뜻이 있는 낱말
  Vendor/Stdict/redirects.tsv                                   버릴 표기 → 바른 표기(뜻풀이가 `→ …`·`‘…’의 잘못`뿐인 표제어)
표제어의 어깨번호·붙임표·삿갓표는 떼고, 파일마다 UTF-8 바이트 순으로 정렬한다(앱이 파일을 비춰 놓고 이분 탐색한다).
같은 꼴에 뜻이 있는 표제어가 하나라도 있으면 바른 낱말이고 버릴 표기에는 넣지 않는다(`삼춘`: 삼촌의 잘못 / 봄의 석 달).
"""
import glob
import json
import os
import re
import sys

source = sys.argv[1]
root = sys.argv[2] if len(sys.argv) > 2 else os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "..")
ITEM = re.compile(r"<item>(.*?)</item>", re.S)


def values(tag, text):
    return re.findall(r"<%s>(?:<!\[CDATA\[)?(.*?)(?:\]\]>)?</%s>" % (tag, tag), text, re.S)


def clean(word):
    return re.sub(r"\d+$", "", word).replace("-", "").replace("^", "").replace(" ", "")


def target(definition):
    """`→ 설거지.`, `→ 무02「1」.`, `→ <sp_no>…</sp_no>거시기_`, `‘설거지’의 잘못.` → 설거지"""
    text = re.sub(r"<[^>]+>\d*<[^>]+>|<[^>]+>", "", definition).strip()
    match = re.match(r"^→\s*([가-힣][가-힣\-^ ]*)", text) or re.match(r"^‘([가-힣][가-힣\-^ ]*)\d*’의 (?:잘못|비표준어)", text)
    return clean(match.group(1)) if match else None


def records(folder):
    """표제어마다 (표제어, 단위, 어종, 품사들, 뜻풀이들). 국립국어원 「사전 내려받기」의 JSON과 옛 XML을 모두 읽는다."""
    paths = sorted(glob.glob(os.path.join(folder, "*.json")))
    if paths:
        for path in paths:
            for item in json.load(open(path, encoding="utf-8"))["channel"]["item"]:
                info = item["word_info"]
                parts_of_speech, definitions = [], []
                for part in info.get("pos_info", []):
                    parts_of_speech.append(part.get("pos", ""))
                    for pattern in part.get("comm_pattern_info", []):
                        for sense in pattern.get("sense_info", []):
                            # `definition`은 가리키는 표제어가 빠진 경우가 있다(`→ .`). 원문에는 남아 있다.
                            definitions.append(sense.get("definition_original") or sense.get("definition", ""))
                yield info.get("word", ""), info.get("word_unit", ""), info.get("word_type", ""), parts_of_speech, definitions
        return
    for path in sorted(glob.glob(os.path.join(folder, "*.xml"))):
        for match in ITEM.finditer(open(path, encoding="utf-8").read()):
            item = re.sub(r"<relation_info>.*?</relation_info>", "", match.group(1), flags=re.S)
            head = item.split("<pos_info>")[0]
            yield ((values("word", head) or [""])[0], (values("word_unit", head) or [""])[0], (values("word_type", head) or [""])[0],
                   values("pos", item), values("definition", item))


words, phrases, redirects, parts, loanwords, adverbs = {}, set(), {}, {}, set(), set()
for word, unit, word_type, parts_of_speech, definitions in records(source):
    form = clean(word)
    if unit not in ("단어", "구") or not re.fullmatch("[가-힣]+", form):
        continue
    targets = [target(d) for d in definitions]
    first = (parts_of_speech or [""])[0]
    if definitions and all(targets):
        redirects.setdefault(form, set()).add(targets[0])
        parts.setdefault(form, first)
    elif unit == "단어":
        words[form] = first
        if word_type == "외래어":
            loanwords.add(form)
        if "부사" in parts_of_speech:
            adverbs.add(form)
    else:
        phrases.add(form)

phrases -= set(words)
safe = {form: next(iter(found)) for form, found in redirects.items()
        if form not in words and form not in phrases and len(found) == 1 and next(iter(found)) in words}
output = os.path.join(root, "Sources/JenaNoteKit/Resources/Orthography")
for name, forms in [("stdict-words.txt", words), ("stdict-phrases.txt", phrases), ("stdict-loanwords.txt", loanwords),
                    ("stdict-adverbs.txt", adverbs)]:
    with open(os.path.join(output, name), "wb") as file:
        file.write(b"\n".join(sorted(form.encode("utf-8") for form in forms)) + b"\n")
with open(os.path.join(root, "Vendor/Stdict/redirects.tsv"), "w", encoding="utf-8") as file:
    file.write("버릴 표기\t바른 표기\t품사\n")
    for form in sorted(safe):
        file.write(f"{form}\t{safe[form]}\t{parts[form]}\n")
print(f"낱말 {len(words):,} (외래어 {len(loanwords):,}, 부사 {len(adverbs):,})  구 {len(phrases):,}  버릴 표기 {len(safe):,} (안내 {len(redirects):,} 가운데 다른 뜻의 바른 말과 겹치지 않는 것)")
