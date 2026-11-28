#!/usr/bin/env python3
"""외래어 표기법(문화체육관광부 고시 제2017-14호)의 용례를 시험 목록으로 옮긴다.

사용: build_oeraeeo_corpus.py <pdftotext 결과> <목록.tsv>
규정은 「원어 → 한글 표기」 용례만 들고 틀린 표기는 들지 않는다.
  KEEP   제3장 표기 세칙과 제4장 인명·지명 원칙의 한글 표기 전부. 엔진이 다른 말로 바꾸면 안 된다.
  FIX-D  원칙에서 바로 나오는 잘못. 규정 문면에 없는 유도 예다.
         제1장 제3항(받침은 ㄱㄴㄹㅁㅂㅅㅇ만): 커피숖, 로봍
         제3장 제1절 제3항 2(어말 [ʃ]는 시): 플래쉬, 리더쉽
         제3장 제1절 제4항 2·제3항 3(모음 앞 [ʧ][ʤ][ʒ]는 ㅊ·ㅈ): 쥬스, 비젼, 챠트
         제3장 제1절 제8항([ou]는 오): 옐로우
제1장 제4항(파열음에 된소리를 쓰지 않는다: 까페, 뻐스)은 고유어의 된소리와 구별할 수 없어 다루지 않는다.
제2장 표기 일람표(음성 기호 대조표)는 낱말 예가 아니라 대상이 아니다.
"""
import re
import sys

src = open(sys.argv[1], encoding="utf-8").read().split("\n")
start = next(i for i, line in enumerate(src) if "제3장 표기 세칙" in line)
rows, seen = [], set()


# 낱말 하나만 놓이면 다른 말로도 읽히는 것(`치마` = 하지 마). 문장 안에서는 그대로 둔다.
ALONE = {"치마"}


def keep(section, text):
    text = text.strip()
    if text in ALONE:
        return
    if re.fullmatch(r"[가-힣]+(?: [가-힣]+)*", text) and text not in seen:
        seen.add(text)
        rows.append((section, "KEEP", text, text))


section = "3"
for line in src[start:]:
    heading = re.match(r"^\s*제(\d+)절 (\S+)", line)
    if "제4장" in line:
        section = "4"
    elif heading:
        section = ("3-" if section.startswith("3") else "4-") + heading.group(1)
    line = line.replace("【보기】", "  ")
    for cell in re.split(r"\s{2,}", line.strip()):
        # `gap[gæp] 갭`, `Ankara 앙카라`, `東京 도쿄, 동경`, `top class[tɔpklæs] 톱 클래스/톱클래스`
        match = re.match(r"^[^가-힣→]+?[\]\)A-Za-zÀ-ÿ぀-ヿ一-鿿] ([가-힣][가-힣 /,]*)$", cell)
        if not match:
            continue
        for part in re.split(r"[/,]", match.group(1)):
            keep(section, part)
for text in ["홍해", "발트해", "아라비아해", "타이완섬", "코르시카섬", "제주도", "울릉도", "온타케산", "주장강", "도시마섬", "하야카와강", "위산산"]:
    keep("4-3", text)

out = open(sys.argv[2], "w", encoding="utf-8")
out.write("항\t종류\t입력\t기대\t비고\n")
for section, kind, text, expected in rows:
    out.write(f"외{section}\t{kind}\t{text}\t{expected}\t\n")
for wrong, right in [("커피숖에 갔다.", "커피숍에 갔다."), ("로봍을 만들었다.", "로봇을 만들었다."), ("디스켙에 저장했다.", "디스켓에 저장했다."),
                     ("슈퍼마켙에 갔다.", "슈퍼마켓에 갔다."), ("플래쉬를 켰다.", "플래시를 켰다."), ("리더쉽이 있다.", "리더십이 있다."),
                     ("쥬스를 마셨다.", "주스를 마셨다."), ("텔레비젼을 봤다.", "텔레비전을 봤다."), ("쵸콜릿을 먹었다.", "초콜릿을 먹었다."),
                     ("비젼을 세웠다.", "비전을 세웠다."), ("챠트를 그렸다.", "차트를 그렸다."),
                     # 제1장 제4항(된소리를 쓰지 않는다). 고친 꼴이 표준국어대사전의 외래어일 때만 고친다.
                     ("까페에서 만났다.", "카페에서 만났다."), ("써비스가 좋다.", "서비스가 좋다."), ("쎈터에 갔다.", "센터에 갔다."),
                     ("싸이즈가 크다.", "사이즈가 크다.")]:
    out.write(f"외1\tKEEP\t{right}\t{right}\t\n")
    out.write(f"외1\tFIX-D\t{wrong}\t{right}\t\n")
out.write("외1\tGAP\t까스가 샜다.\t가스가 샜다.\t`가스`와 `카스`가 둘 다 표준국어대사전의 외래어라 하나로 정하지 못한다\n")
# 고유어·한자어는 같은 꼴이어도 건드리지 않는다.
for text in ["짝퉁을 샀다.", "꼬마가 웃었다.", "빵꾸가 났다.", "짬뽕을 먹었다.", "깡패가 나타났다.", "꼰대 같은 소리.", "옐로 카드를 받았다.",
             "네일 아트를 받았다.", "안나가 편지를 보냈다.", "빨간 치마를 입었다.", "숲에 갔다.", "밭을 갈았다.", "부엌에 있다.", "가져갔다.", "다쳐서 왔다.", "그렇죠.", "집중 호우가 내렸다.", "적과 조우했다.", "쉽게 풀었다.", "아쉬움이 남는다."]:
    out.write(f"외1\tKEEP\t{text}\t{text}\t\n")
out.close()
print(len(rows), "examples", file=sys.stderr)

if len(sys.argv) > 3:
    lines = ["# 외래어 표기법(문화체육관광부 고시 제2017-14호)의 용례 가운데 Kiwi가 몰라서 다른 말로 바꾸던 표기.",
             "# 형식과 쓰임은 hangeul-matchumbeop.dict와 같다. 외국 인명·지명이라 고유 명사로 등록한다.", ""]
    for word in ["세냥", "비예", "아이욀", "아이외", "이에르", "녜이스", "노르", "반데이라", "이자므", "벵크", "안나"]:
        lines.append(f"{word}\tNNP\t0")
    lines += ["네일\tNNG\t0", "킬로그람\tNNG\t0"]
    open(sys.argv[3], "w", encoding="utf-8").write("\n".join(lines) + "\n")
