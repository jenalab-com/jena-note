#!/bin/bash
# 규정 예시 목록을 실제 교정 엔진에 돌린다. 저장소 루트에서: bash "test/맞춤법규정_2026-11-26/run-probe.sh" <로그 이름> [목록.tsv]
# 엔진 소스 두 파일과 probe.swift를 Kiwi 정적 라이브러리에 직접 묶어 빌드하므로 앱 전체 빌드가 필요 없다(약 30초).
set -e
cd "$(dirname "$0")/../.."
H=Vendor/Kiwi/Kiwi.xcframework/macos-arm64_x86_64
D="test/맞춤법규정_2026-11-26"
mkdir -p .build/orthography-probe
if ! xcrun swiftc -O -parse-as-library Sources/JenaNoteKit/proofreading/KiwiProofreadingEngine.swift \
    Sources/JenaNoteKit/proofreading/KoreanOrthographyRules.swift Sources/JenaNoteKit/proofreading/StandardDictionary.swift "$D/probe.swift" \
    -I $H/Headers -L $H -lkiwi -lc++ -o .build/orthography-probe/probe 2> .build/orthography-probe/build.log; then
    grep -A6 "error" .build/orthography-probe/build.log | head -40
    echo "probe build failed: results would come from an old binary" >&2
    exit 1
fi
.build/orthography-probe/probe Sources/JenaNoteKit/Resources/KiwiModel \
    "${2:-Tests/JenaNoteKitTests/Orthography/hangeul-matchumbeop.tsv}" > "$D/$1.log" 2>&1
tail -9 "$D/$1.log"
