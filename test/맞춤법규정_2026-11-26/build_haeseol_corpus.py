#!/usr/bin/env python3
"""『한글 맞춤법·표준어 규정 해설』(국립국어원 2018) 본문의 예를 시험 목록과 사전으로 옮긴다.

사용: build_haeseol_corpus.py <pdftotext 결과> <haeseol-parts 폴더> <목록.tsv> [사전.dict]

해설은 264쪽 줄글이라 구간 9개로 나누어 읽고(지시문은 haeseol-parts/PROMPT.md), 각 구간이 낸
`줄번호 항 종류 입력 기대 비고` 줄을 여기서 걸러 합친다. 규정 본문을 다시 실은 부분과 표준 발음법 해설은 대상이 아니다.
  - 인용한 줄 번호 앞뒤 5줄 안에 그 표기가 글자 그대로 없으면 버린다(옮기다 생긴 잘못을 거른다).
  - KEEP: 해설이 바른 표기·허용 표기로 든 예와, 나중에 표준어로 추가된 말(비고 `추가 표준어`).
  - FIX: 해설이 틀렸다고 명시한 짝 가운데 아래 ACCEPTED에 고른 것만. 소리대로 적어 본 가상의 표기(`구거`, `궁민`, `따카다`),
    다른 뜻으로 바른 말(`얼룩이`, `귓밥`, `바램`), 낱말 선택(`귀후비개`, `알타리김치`)은 넣지 않는다.
  - FIX-D: 해설 문면에는 없지만 조항에서 바로 나오는 흔한 잘못(제35항 붙임 2 `되서`, 제18항 4 `담궜다`).
"""
import glob
import re
import sys

src = open(sys.argv[1], encoding="utf-8").read().split("\n")


def near(number, text):
    window = re.sub(r"\s+", "", "".join(src[max(0, number - 6):number + 5]))
    return re.sub(r"\s+", "", text).rstrip(".") in window


# (항, 버릴 표기, 바른 표기, 품사). 품사가 None이면 사전이 아니라 규칙이 맡는다.
ACCEPTED = [
    ("12", "고냉지", "고랭지", "NNG"), ("29", "이틀날", "이튿날", "NNG"), ("30", "갯수", "개수", "NNG"), ("30", "촛점", "초점", "NNG"),
    ("30", "기찻간", "기차간", "NNG"), ("30", "전셋방", "전세방", "NNG"), ("31", "수코양이", "수고양이", "NNG"),
    ("31", "암코양이", "암고양이", "NNG"), ("38", "뜨여쓰기", "띄어쓰기", "NNG"), ("40", "아뭏든", "아무튼", "MAG"),
    ("40", "하옇든", "하여튼", "MAG"), ("표8", "애숭이", "애송이", "NNG"), ("표8", "오똑", "오뚝", "XR"), ("표8", "앗어", "아서", "IC"),
    ("표8", "앗어라", "아서라", "IC"), ("표10", "으레이", "으레", "MAG"), ("표10", "으레히", "으레", "MAG"),
    ("표19", "너부렝이", "너부렁이", "NNG"), ("표26", "우뢰", "우레", "NNG"),
    ("54", "곱배기", "곱빼기", "NNG"),      # 해설이 `-빼기`로 든 말. 틀린 꼴은 문면에 없고 제54항 표(이맛배기 → 이마빼기)에 준한다.
    ("34", "따았다", "땄다", None), ("34", "건너었다", "건넜다", None), ("35", "오았다", "왔다", None), ("35", "오아라", "와라", None),
    ("40", "이러튼", "이렇든", None), ("40", "저러튼", "저렇든", None), ("40", "그러튼", "그렇든", None), ("40", "어떠튼", "어떻든", None),
    ("표16", "머물어", "머물러", None), ("표16", "서둘어서", "서둘러서", None), ("표16", "서툴었다", "서툴렀다", None),
    ("표26", "아니예요", "아니에요", None), ("표26", "아니여요", "아니어요", None),
]
accepted = {(wrong, right) for _, wrong, right, _ in ACCEPTED}
# 문장으로 든 띄어쓰기 짝(제46·47항의 ×)은 모두 받는다.
SPACING = {"46", "47"}
# 구간이 KEEP으로 옮겼지만 목록에 두지 않는 것: 틀린 표기를 설명하려고 든 말, 문맥이 있어야 바른 말.
DROPPED = {
    "부부의날", "강조의허위",    # 제49·50항이 허용한 붙여쓰기. 조사 뒤를 띄우라는 제안과 구별하지 못한다(알려진 한계).
}

rows, seen = [], set()
for path in sorted(glob.glob(sys.argv[2] + "/part-*.tsv")):
    for line in open(path, encoding="utf-8"):
        cells = line.rstrip("\n").split("\t")
        if len(cells) < 5 or not cells[0].isdigit():
            continue
        number, article, kind, text, expected = int(cells[0]), cells[1], cells[2], cells[3].strip(), cells[4].strip()
        note = cells[5] if len(cells) > 5 else ""
        if not re.search(r"[가-힣]", text) or re.search(r"[\[\]()~→/\-…·ㄱ-ㅎㅏ-ㅣ]|\s{2,}", text + expected):
            continue
        if not near(number, text) or (kind == "FIX" and not near(number, expected)):
            continue
        if kind == "KEEP":
            if text in DROPPED or len(text) == 1 or (kind, text) in seen:
                continue
            seen.add((kind, text))
            rows.append((article, "KEEP", text, text, "추가 표준어" if "추가 표준어" in note else ""))
        elif kind == "FIX" and ((text, expected) in accepted or (article in SPACING and " " in expected)):
            if (kind, text) not in seen:
                seen.add((kind, text))
                rows.append((article, "FIX", text, expected, ""))

for article, wrong, right, tag in ACCEPTED:
    form = lambda stem: stem + ("하다" if tag == "XR" else "")
    for kind, text, expected in [("KEEP", form(right), form(right)), ("FIX", form(wrong), form(right))]:
        if (kind, text) not in seen:
            seen.add((kind, text))
            rows.append((article, kind, text, expected, ""))
for article, wrong, right in [
    ("35", "일이 잘 되서 기쁘다.", "일이 잘 돼서 기쁘다."), ("35", "이제 가도 되요?", "이제 가도 돼요?"), ("35", "꼭 가야 되.", "꼭 가야 돼."),
    ("35", "늦어도 되도 괜찮다.", "늦어도 돼도 괜찮다."), ("35", "지금 가야 되야 한다.", "지금 가야 돼야 한다."),
    ("35", "부자가 돼고 싶다.", "부자가 되고 싶다."), ("35", "어른이 돼면 알게 된다.", "어른이 되면 알게 된다."),
    ("35", "말이 돼는 소리를 해라.", "말이 되는 소리를 해라."), ("35", "나중에 뵈요.", "나중에 봬요."),
    ("18", "김치를 담궜다.", "김치를 담갔다."), ("18", "문을 잠궜다.", "문을 잠갔다."), ("18", "문을 잠궈라.", "문을 잠가라."),
    ("39", "그렇쟎아.", "그렇잖아."), ("39", "귀챦다.", "귀찮다."), ("40", "아뭏든 가 보자.", "아무튼 가 보자."),
    ("47", "생각해보니 그렇다.", "생각해 보니 그렇다."), ("47", "이야기해주었다.", "이야기해 주었다."),
    ("40", "그러면 않된다.", "그러면 안 된다."), ("40", "일이 잘 않됐다.", "일이 잘 안 됐다."),
]:
    for kind, text, expected in [("KEEP", right, right), ("FIX-D", wrong, right)]:
        if (kind, text) not in seen:
            seen.add((kind, text))
            rows.append((article, kind, text, expected, ""))
for sentence in ["일이 잘 돼서 기쁘다.", "돼지가 운다.", "그렇게 하지 않고 떠났다.", "먹지 않았다.", "그렇게 하면 안 돼요.", "가도 돼.", "말해 주었다.", "구해본다.", "돼지고기를 샀다.",
                 "그는 의사가 되었다.", "이제 됐다."]:
    if ("KEEP", sentence) not in seen:
        seen.add(("KEEP", sentence))
        rows.append(("문장", "KEEP", sentence, sentence, ""))

GAPS = {}
for text in ["좀더큰 이새차", "내것네것", "물한병", "물한 병"]:
    GAPS[text] = "단음절어를 셋 이상 붙인 것. 어디를 띄울지는 뜻의 단위에 달렸다(물 한병 ○, 물한 병 ×)"
GAPS["늘더 자."] = "부사 + 부사를 붙인 것. 합성어와 구별하지 못한다"
for text in ["쫓아내버렸다.", "매달아놓는다.", "집어넣어둔다.", "파고들어본다."]:
    GAPS[text] = "본용언이 합성어인지 알 수 없다(가르쳐주다·깨뜨려버리다는 붙여 쓸 수 있다)"
out = open(sys.argv[3], "w", encoding="utf-8")
out.write("항\t종류\t입력\t기대\t비고\n")
for article, kind, text, expected, note in rows:
    gap = GAPS.pop(text, "") if kind != "KEEP" else ""
    out.write("\t".join([article, "GAP" if gap else kind, text, expected, gap or note]) + "\n")
out.close()
assert not GAPS, GAPS
counts = {}
for _, kind, *_ in rows:
    counts[kind] = counts.get(kind, 0) + 1
print(len(rows), "rows", counts, file=sys.stderr)

if len(sys.argv) > 4:
    lines = ["# 『한글 맞춤법·표준어 규정 해설』(국립국어원 2018) 본문에서 옮긴 Kiwi 추가 사전.",
             "# 형식과 쓰임은 hangeul-matchumbeop.dict와 같다. 해설이 틀렸다고 명시한 표기만 넣는다.",
             "# 이 파일은 test/맞춤법규정_2026-11-26/build_haeseol_corpus.py의 표에서 만든다.", ""]
    for article, wrong, right, tag in ACCEPTED:
        if tag:
            lines += [f"# {'표준어 규정 ' if article.startswith('표') else ''}제{article.lstrip('표')}항 해설", f"{wrong}\t{right}/{tag}\t0"]
    lines += ["# 해설이 바른 표기로 든 말 가운데 Kiwi가 모르는 것"]
    for word, tag in [("건뜻", "MAG"), ("게제", "NNG"), ("게방", "NNG"), ("게판", "NNG"), ("배라먹", "VV"), ("누레지", "VV"), ("댁내", "NNG"),
                      ("딴기적", "VA"), ("속고삿", "NNG"), ("겉고삿", "NNG"), ("강중강중", "MAG"), ("께름직", "XR"), ("꺼림직", "XR"),
                      ("앞엣것", "NNG"), ("뒤엣것", "NNG")]:
        lines.append(f"{word}\t{tag}\t0")
    lines += ["# 제18항 3: 누렇다 - 누레(모음 조화)", "누레\t누렇/VA-I + 어/EC\t0"]
    open(sys.argv[4], "w", encoding="utf-8").write("\n".join(lines) + "\n")
