#!/usr/bin/env python3
"""한글 맞춤법(문화체육관광부 고시 제2017-12호) 예시를 교정 엔진 시험 목록으로 옮긴다.

입력: `pdftotext -layout`으로 뽑은 고시 본문 텍스트.
출력: Tests/JenaNoteKitTests/Orthography/hangeul-matchumbeop.tsv (항, 종류, 입력, 기대, 비고).
  KEEP   규정이 바른 표기로 든 예. 엔진이 바꾸면 안 된다.
  FIX    규정이 「ㄴ을 버림」으로 명시한 표기. ㄱ으로 고쳐야 한다.
  FIX-D  규정 문면에는 없지만 조항을 그대로 어긴 표기(유도한 예).
  GAP    고쳐야 하지만 지금 엔진이 판정하지 못하는 표기. 비고에 까닭을 적는다. 잘못 바꾸지만 않으면 된다.
다른 뜻으로 바른 말이 되는 ㄴ(가치, 거치다, 장군 …)은 FIX에서 빼고 KEEP으로 넣는다.
줄 번호는 2026-11-26에 뽑은 텍스트 기준이다.
"""
import re
import sys

src = open(sys.argv[1], encoding="utf-8").read().split("\n")
rows = []
warnings = []
SEP = "\U000F0810"      # 표의 세로줄
BULLET = "\U000F00DA"   # 부록의 예시 머리표
HANGUL = re.compile(r"^[가-힣]+$")


def keep(article, text):
    rows.append((article, "KEEP", text, text))


def fix(article, wrong, right, derived=False):
    rows.append((article, "FIX-D" if derived else "FIX", wrong, right))


def clean(token):
    token = token.strip()
    if token.startswith("(") and token.endswith(")") and token.count("(") == 1:
        token = token[1:-1]                      # (우니)
    token = re.sub(r"\([^)]*\)", "", token)      # 계수(桂樹), 목거리(목병)
    token = re.sub(r"\[[^\]]*\]", "", token)     # 뭇[衆]
    return token.strip(" :,.")


def lines(first, last=None):
    return src[first - 1:(last or first)]


def words(article, first, last=None):
    for line in lines(first, last):
        for token in line.replace(SEP, " ").split():
            for part in clean(token).split("/"):
                if HANGUL.match(part):
                    keep(article, part)


def pairs(article, first, last=None, valid=(), exclude=()):
    """ㄱ ㄴ | ㄱ ㄴ 표. ㄱ은 KEEP, ㄴ은 FIX."""
    for number, line in enumerate(lines(first, last), first):
        for half in line.split(SEP):
            fields = [clean(f) for f in re.split(r"\s{2,}", half.strip()) if f.strip()]
            if not fields:
                continue
            if len(fields) != 2:
                warnings.append(f"{number}: {fields}")
                continue
            right, wrong = fields
            keep(article, right)
            if wrong in valid:
                keep(article, wrong)
            elif wrong not in exclude:
                fix(article, wrong, right)


def sentences(article, first, last=None):
    for line in lines(first, last):
        for field in re.split(r"\s{2,}", line.replace(SEP, "  ").strip()):
            field = re.sub(r"\([^)가-힣]*\)", "", field).strip()   # 한자 병기만 지운다
            if re.search(r"[가-힣]", field):
                keep(article, field)


def sentence_pairs(article, first, last=None):
    for number, line in enumerate(lines(first, last), first):
        fields = [f for f in re.split(r"\s{2,}", line.strip()) if f]
        if len(fields) != 2:
            warnings.append(f"{number}: {fields}")
            continue
        keep(article, fields[0])
        fix(article, fields[1], fields[0])


def each(article, *texts):
    for text in texts:
        keep(article, text)


# ── 제3장 소리에 관한 것 ─────────────────────────────────────────────
words("5", 50, 52); words("5", 56, 57); words("5", 62, 63)
each("5", "싹둑싹둑")
# `끄치`는 `끝이`(명사 + 조사)의 소리 적기라 한 낱말로 고칠 수 없다.
pairs("6", 71, 75, valid={"가치", "거치다", "다치다", "무치다"}, exclude={"마지", "끄치"})
words("7", 81, 83)
pairs("8", 91, 94, valid={"사레"}, exclude={"게수", "게시다"})
words("8", 100)
pairs("9", 106, 112, valid={"보니", "오니"}, exclude={"의이", "본이", "씨어", "티어", "히다"})
fix("9", "옷감의 무니가 곱다.", "옷감의 무늬가 곱다.")
pairs("10", 120, 122)
each("10", "냥", "냥쭝", "몇 년")
words("10", 130); words("10", 135); words("10", 139)
pairs("11", 145, 146); pairs("11", 151)
each("11", "몇 리냐?", "그럴 리가 없다.")
words("11", 160, 162)
pairs("11", 167, 171)
each("11", "실패율", "백분율"); fix("11", "실패률", "실패율"); fix("11", "백분률", "백분율")
words("11", 176); each("11", "국련", "한시련"); words("11", 185, 186); words("11", 191)
pairs("12", 197, 199)
words("12", 206, 208); words("12", 212, 213)
pairs("13", 221, 228)

# ── 제4장 형태에 관한 것 ─────────────────────────────────────────────
words("14", 236, 249); words("14", 254, 257)
words("15", 263, 285)
words("15", 291, 293); words("15", 295)
# 붙임 2·3: 종결 `-오`와 연결 `이요`. `책이요.`(조사 요)·`아니요`(감탄사)는 문맥에 따라 바르므로 FIX로 두지 않는다.
each("15", "이것은 책이오.", "이리로 오시오.", "이것은 책이 아니오.",
     "이것은 책이요, 저것은 붓이요, 또 저것은 먹이다.")
fix("15", "이리로 오시요.", "이리로 오시오.")
words("16", 321, 325); words("16", 329, 337)
words("17", 341, 343)
words("18", 351); words("18", 356, 359)
each("18", "마지못하다", "마지않다", "하다마다", "하자마자", "하지 마라", "하지 마")
words("18", 368, 371); words("18", 375, 379); words("18", 383, 386); words("18", 390, 393)
words("18", 397, 403); words("18", 408); words("18", 412, 413); words("18", 417)
words("18", 421, 424); words("18", 428, 431)
words("19", 441, 442); words("19", 446, 447); words("19", 451, 452); words("19", 456)
words("19", 465, 466); words("19", 472, 474); words("19", 476, 477); words("19", 479)
words("20", 486); words("20", 490, 491); words("20", 495, 496)
words("21", 504); words("21", 508, 511); words("21", 520, 523); words("21", 525)
words("22", 532, 536)
each("22", "도리다", "드리다", "고치다", "바치다", "부치다", "거두다", "미루다", "이루다")
words("22", 546, 549); words("22", 553)
# `쌕쌔기`는 여칫과 곤충의 이름으로는 표준어다(해설). 제트기 `쌕쌕이`의 잘못인지는 뜻에 달렸다.
pairs("23", 559, 564, valid={"쌕쌔기"})
words("23", 573, 575)
pairs("24", 581, 588)
words("25", 596); words("25", 600); words("25", 604)
words("26", 611); words("26", 615)
words("27", 621, 622); words("27", 627, 632); words("27", 636); words("27", 640, 641); words("27", 645, 647)
words("28", 652, 655)
words("29", 659, 662)
words("30", 670, 675); words("30", 681, 682); words("30", 684, 685); words("30", 690, 693)
words("30", 695); words("30", 697); words("30", 701, 702)
words("31", 709, 711); words("31", 715, 717)
words("32", 724, 727); words("32", 732)
words("33", 737, 745)
# 제34항: `ㅏ, ㅓ`로 끝난 어간은 준 대로만 적는다. 본말 칸은 바른 표기가 아니다(`나아`는 `낫다`의 활용이라 제외).
each("34", "가", "나", "타", "서", "켜", "펴", "갔다", "났다", "탔다", "섰다", "켰다", "폈다")
for wrong, right in [("가았다", "갔다"), ("타았다", "탔다"), ("서었다", "섰다"), ("켜었다", "켰다"), ("펴었다", "폈다")]:
    fix("34", wrong, right)
words("34", 760, 763); words("34", 768, 770)
words("35", 776, 778); words("35", 783, 785); each("35", "놓아", "놔"); words("35", 793, 797)
words("36", 802, 807)
words("37", 813, 815)
words("38", 820, 823)
each("39", "그렇지 않은", "그렇잖은", "적지 않은", "적잖은", "만만하지 않다", "만만찮다", "변변하지 않다", "변변찮다")
words("40", 838, 840); words("40", 844, 849)
each("40", "거북하지", "거북지", "생각하건대", "생각건대", "생각하다 못해", "생각다 못해",
     "깨끗하지 않다", "깨끗지 않다", "넉넉하지 않다", "넉넉지 않다", "못하지 않다", "못지않다",
     "섭섭하지 않다", "섭섭지 않다", "익숙하지 않다", "익숙지 않다")
for wrong, right in [("거북치", "거북지"), ("생각컨대", "생각건대"), ("생각타 못해", "생각다 못해"),
                     ("깨끗치 않다", "깨끗지 않다"), ("넉넉치 않다", "넉넉지 않다"),
                     ("섭섭치 않다", "섭섭지 않다"), ("익숙치 않다", "익숙지 않다")]:
    fix("40", wrong, right, derived=True)
words("40", 861, 862)

# ── 제5장 띄어쓰기 ───────────────────────────────────────────────────
words("41", 870, 872)
# `꽃 마저 졌다`는 부사 `마저`(남김없이)로도 읽혀 넣지 않는다.
for wrong, right in [("꽃 이 피었다.", "꽃이 피었다."),
                     ("꽃 에서부터 시작한다.", "꽃에서부터 시작한다."), ("꽃 으로만 꾸몄다.", "꽃으로만 꾸몄다."),
                     ("꽃 이나마 피었다.", "꽃이나마 피었다."), ("이것은 꽃 입니다.", "이것은 꽃입니다."),
                     ("꽃 처럼 곱다.", "꽃처럼 곱다."), ("어디 까지나 내 생각이다.", "어디까지나 내 생각이다."),
                     ("거기 도 비가 온다.", "거기도 비가 온다.")]:
    fix("41", wrong, right, derived=True)
sentences("42", 878, 880)
for wrong, right in [("아는것이 힘이다.", "아는 것이 힘이다."), ("나도 할수 있다.", "나도 할 수 있다."),
                     ("먹을만큼 먹어라.", "먹을 만큼 먹어라."), ("아는이를 만났다.", "아는 이를 만났다."),
                     ("네가 뜻한바를 알겠다.", "네가 뜻한 바를 알겠다."), ("그가 떠난지가 오래다.", "그가 떠난 지가 오래다.")]:
    fix("42", wrong, right, derived=True)
sentences("43", 886, 888)
sentences("43", 892, 895)
each("43", "두 시 삼십 분 오 초", "제일 과", "삼 학년", "육 층", "10 개", "7 미터")
# `차 한대`, `옷 한벌`, `집 한채`는 단음절어가 셋 이어져 제46항이 허용한다(해설: 물 한 병/물 한병).
each("43", "차 한대", "옷 한벌", "집 한채")
for wrong, right in [("소 한마리", "소 한 마리"), ("연필 한자루", "연필 한 자루"), ("신 두켤레", "신 두 켤레"),
                     ("사과 한개를 샀다.", "사과 한 개를 샀다."), ("올해 열살이 되었다.", "올해 열 살이 되었다.")]:
    fix("43", wrong, right, derived=True)
each("44", "십이억 삼천사백오십육만 칠천팔백구십팔", "12억 3456만 7898")
sentences("45", 904, 906)
for wrong, right in [("국장겸 과장", "국장 겸 과장"), ("열내지 스물", "열 내지 스물"),
                     ("책상, 걸상등이 있다", "책상, 걸상 등이 있다"), ("이사장및 이사들", "이사장 및 이사들"),
                     ("사과, 배, 귤등등", "사과, 배, 귤 등등"), ("사과, 배등속", "사과, 배 등속"),
                     ("부산, 광주등지", "부산, 광주 등지")]:
    fix("45", wrong, right, derived=True)
sentences("46", 910)
each("46", "좀 더 큰 것", "이 말 저 말", "한 잎 두 잎")
sentences("47", 918, 926)
sentences("47", 931); sentences("47", 936, 937)
for wrong, right in [("책을 읽어도보고…….", "책을 읽어도 보고……."), ("그가 올 듯도하다.", "그가 올 듯도 하다."),
                     ("잘난 체를한다.", "잘난 체를 한다.")]:
    fix("47", wrong, right, derived=True)
each("48", "김양수", "서화담", "채영신 씨", "최치원 선생", "박동식 박사", "충무공 이순신 장군",
     "남궁억", "남궁 억", "독고준", "독고 준", "황보지봉", "황보 지봉")
for wrong, right in [("채영신씨", "채영신 씨"), ("최치원선생", "최치원 선생"), ("박동식박사", "박동식 박사")]:
    fix("48", wrong, right, derived=True)
sentences("49", 955, 956)
sentences("50", 962, 963)

# ── 제6장 그 밖의 것 ─────────────────────────────────────────────────
words("51", 973, 977); words("51", 981, 982); words("51", 990, 994)
# 뒤바꾼 꼴. `극이·급이·속이·열심이`처럼 명사 + 조사로 읽히는 것은 뺀다.
for stem in ["가붓", "깨끗", "나붓", "느긋", "둥긋", "따뜻", "반듯", "버젓", "산뜻", "의젓",
             "가까", "날카로", "대수로", "번거로", "많", "헛되", "겹겹", "일일", "집집", "틈틈"]:
    fix("51", stem + "히 보았다.", stem + "이 보았다.", derived=True)
for stem in ["엄격", "정확", "솔직", "가만", "간편", "나른", "각별", "소홀", "쓸쓸", "정결", "과감", "꼼꼼",
             "답답", "섭섭", "공평", "당당", "상당", "조용", "간소", "고요"]:
    fix("51", stem + "이 보았다.", stem + "히 보았다.", derived=True)
words("52", 999, 1007)
# 표준국어대사전과 대조해 뺀 것: `수낙`(감기의 다른 말), `논난`(논란의 원말), `초팔일`(매달 여드렛날)은 바른 낱말이다.
each("52", "논난", "초팔일")
for wrong, right in [("허낙", "허락"), ("곤난", "곤란"), ("희노애락", "희로애락"),
                     ("오륙월", "오뉴월"), ("육월", "유월"), ("십월", "시월")]:
    fix("52", wrong, right, derived=True)
# 제53항: 어미 표의 ㄴ을 실제 활용형으로 옮긴다.
for right, wrong in [("어디로 갈거나.", "어디로 갈꺼나."), ("그럴걸 그랬다.", "그럴껄 그랬다."), ("내가 할게.", "내가 할께."),
                     ("자네 말이 옳을세.", "자네 말이 옳을쎄."), ("누가 볼세라 숨었다.", "누가 볼쎄라 숨었다."),
                     ("볼수록 좋다.", "볼쑤록 좋다."), ("올지 모르겠다.", "올찌 모르겠다."),
                     ("마땅히 지킬지니라.", "마땅히 지킬찌니라."), ("죽을지라도 가겠다.", "죽을찌라도 가겠다."),
                     ("그대로 행할지어다.", "그대로 행할찌어다."), ("죽을지언정 굽히지 않겠다.", "죽을찌언정 굽히지 않겠다."),
                     ("사정이 그러할진대 어쩌겠나.", "사정이 그러할찐대 어쩌겠나."), ("마땅히 그러할진저.", "마땅히 그러할찐저."),
                     ("그것은 아니올시다.", "그것은 아니올씨다.")]:
    keep("53", right)
    fix("53", wrong, right)
each("53", "어디로 갈까?", "이 일을 어찌할꼬?", "지금 갑니까?", "제가 가오리까?", "내가 질쏘냐?")
pairs("54", 1040, 1048, valid={"일군", "장군"})
each("55", "입을 맞춘다.", "양복을 맞춘다.", "다리를 뻗친다.", "멀리 뻗친다.")
fix("55", "양복을 마춘다.", "양복을 맞춘다."); fix("55", "다리를 뻐친다.", "다리를 뻗친다.")
sentence_pairs("56", 1062, 1066)
each("56", "배든지 사과든지 마음대로 먹어라.", "가든지 오든지 마음대로 해라.")
fix("56", "배던지 사과던지 마음대로 먹어라.", "배든지 사과든지 마음대로 먹어라.")
fix("56", "가던지 오던지 마음대로 해라.", "가든지 오든지 마음대로 해라.")
# 제57항: 뜻으로 구별하는 말. 표제어와 용례는 모두 바른 표기다.
for line in lines(1077, 1199):
    fields = [f.strip() for f in re.split(r"\s{2,}", line.strip()) if f.strip()]
    if not fields or re.match(r"^- \d+ -$", line.strip()):
        continue
    if line.startswith("(그렇게"):
        continue
    example = fields[-1]
    if len(fields) == 2 and HANGUL.match(fields[0]):
        keep("57", fields[0])
    example = example.replace("그럼으로(써)", "그럼으로써")
    if re.search(r"[가-힣]", example) and not example.startswith(("그러므로(", "그럼으로(", "놀음(")):
        keep("57", example)
    elif len(fields) == 1:
        warnings.append(f"57: {fields}")
each("57", "그는 부지런하다. 그러므로 잘 산다.", "그는 열심히 공부한다. 그럼으로써 은혜에 보답한다.",
     "그는 열심히 공부한다. 그럼으로 은혜에 보답한다.", "즐거운 놀음.",
     "나를 찾아오느니보다 집에 있거라.", "오는 이가 가는 이보다 많다.",
     "나를 미워하리만큼 그에게 잘못한 일이 없다.", "찬성할 이도 반대할 이만큼이나 많을 것이다.",
     "공부하러 간다.", "서울 가려 한다.", "사람으로서 그럴 수는 없다.", "닭으로써 꿩을 대신했다.",
     "그가 나를 믿으므로 나도 그를 믿는다.", "그는 믿음으로써 산 보람을 느꼈다.", "그는 믿음으로 산 보람을 느꼈다.")

# ── 부록 문장 부호: 한 줄에 온전히 실린 예만 옮긴다(줄이 꺾인 예는 문장 부호 해설에서 다룬다) ──
quotes = {"\U000F0854": "『", "\U000F0855": "』", "｢": "「", "｣": "」", "～": "~"}
for number in range(1244, len(src) + 1):
    line = src[number - 1]
    if BULLET not in line:
        continue
    following = src[number] if number < len(src) else ""
    wrapped = bool(following.strip()) and BULLET not in following and not re.match(
        r"^\s*(\(\d+\)|\[붙임|다만|\d+\.|\(가\)|\(나\)|ㄴ\.)", following)
    items = [item.strip() for item in line.split(BULLET)[1:]]
    for index, item in enumerate(items):
        if wrapped and index == len(items) - 1:
            continue
        for old, new in quotes.items():
            item = item.replace(old, new)
        item = re.sub(r"^[ㄱㄴ]\. ", "", item)
        if "̇" in item or re.search(r"\(\s{3,}\)|｛|｝", item) or not re.search(r"[가-힣]", item):
            continue
        keep("부호", re.sub(r"\s{2,}", " ", item))

# 지금 엔진이 판정하지 못하는 표기와 그 까닭.
GAPS = {
    "연필 한자루": "Kiwi가 단위 명사 `자루`를 일반 명사로 분석해 합성어와 구별하지 못한다",
    "사과, 배등속": "`등속`을 `등`+`속`으로 나누어 분석하고, 단음절어가 이어져 제46항 허용과 겹친다",
    "깊든 물이 얕아졌다.": "선택의 `-든`(가든 말든)과 꼴이 같아 뜻으로만 구별된다",
    "그렇게 좋든가?": "선택의 `-든가`(가든가 말든가)와 꼴이 같아 뜻으로만 구별된다",
}
for stem in ["각별", "소홀", "정결", "공평", "상당"]:
    GAPS[stem + "이 보았다."] = "명사 + 주격 조사 `이`로도 읽혀(정결이 으뜸이다) 부사의 잘못으로 단정할 수 없다"

seen = set()
out = open(sys.argv[2], "w", encoding="utf-8")
out.write("항\t종류\t입력\t기대\t비고\n")
for article, kind, text, expected in rows:
    if (kind, text) in seen:
        continue
    seen.add((kind, text))
    note = GAPS.pop(text, "") if kind != "KEEP" else ""
    out.write("\t".join([article, "GAP" if note else kind, text, expected, note]) + "\n")
out.close()
assert not GAPS, GAPS
kinds = {}
for row in rows:
    kinds[row[1]] = kinds.get(row[1], 0) + 1
print(len(seen), "rows", kinds, file=sys.stderr)
for warning in warnings:
    print("WARN", warning, file=sys.stderr)
