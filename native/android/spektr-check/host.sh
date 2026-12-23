#!/usr/bin/env bash
# Linux, JDK 21, Kotlin/JVM, g++. No Android SDK, phone, accounts, network or signing.
set -euo pipefail
cd "$(dirname "$0")/.."
jhome="${JAVA_HOME:-$(dirname "$(dirname "$(readlink -f "$(command -v javac)")")")}"
temp="$(mktemp -d)"
trap 'rm -rf "$temp"' EXIT
sourceK=app/src/main/kotlin/com/linea/messenger
sourceJ=app/src/main/java/com/linea/messenger/spektr
shared=../shared/spektr
mkdir -p "$temp/bridge" "$temp/empty"
"${CXX:-g++}" -std=c++17 -O3 -ffp-contract=off -fexceptions -fwrapv -fPIC -shared \
  -I"$jhome/include" -I"$jhome/include/linux" -I"$shared" app/src/main/cpp/Bridge.cpp "$shared/Invizent.cpp" -o "$temp/libinvizent_spektr.so"
"$jhome/bin/javac" --release 17 -d "$temp/bridge" "$sourceJ/SpektrNative.java"
# Only the Android bitmap adapter below PhotoPixels and its import are excluded.
sed -e '/^import android.graphics.Bitmap$/d' -e '/^object PhotoBitmap {/,$d' "$sourceK/attachments/PhotoPixels.kt" > "$temp/PhotoPixels.kt"
cat > "$temp/BuildConfig.kt" <<'STUB'
package com.linea.messenger
object BuildConfig { var SPEKTR_BENCH = false; var SPEKTR_PHOTO = false; var SPEKTR_LUMA = false }
STUB
python3 - "$temp" <<'PY'
from pathlib import Path
import sys
src=Path("core/src/main/kotlin/com/linea/core/servers/ServerList.kt").read_text()
s=src.index('    fun chooseServer(')
e=src.index('    /**',src.index('    internal fun chooseMeasured(',s))
Path(sys.argv[1],"Rank.kt").write_text("package com.linea.core.servers\nobject ServerListRules {\n"+src[s:e]+"}\n")
PY
kotlinc -version
kotlinc -jvm-target 17 -cp "$temp/bridge" "$temp/"*.kt "$sourceK/spektr/WaveSummary.kt" spektr-check/Host.kt -include-runtime -d "$temp/test.jar"
run() { "$jhome/bin/java" -Xms32m -Xmx384m -XX:+UseSerialGC -Djava.library.path="$1" -cp "$temp/test.jar:$temp/bridge" HostKt "${@:2}"; }
run "$temp/empty" fallback
run "$temp" check
for op in photo2 photo4 document wave waveDraft route; do
  for backend in kotlin spektr; do run "$temp" "$op" "$backend"; done
done
