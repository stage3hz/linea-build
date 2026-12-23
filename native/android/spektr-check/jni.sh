#!/usr/bin/env bash
# Linux, OpenJDK 21, C++17. Using java -m also works on systems that omit the javac launcher.
set -euo pipefail
cd "$(dirname "$0")/.."
jhome="${JAVA_HOME:-$(dirname "$(dirname "$(readlink -f "$(command -v java)")")")}"
headers="${JNI_INCLUDE:-$jhome/include}"
temp="$(mktemp -d)"
trap 'rm -rf "$temp"' EXIT
mkdir "$temp/empty"
"${CXX:-g++}" -std=c++17 -O3 -Wall -Wextra -Werror -fPIC -shared -fwrapv -ffp-contract=off -fexceptions \
  -I"$headers" -I"$headers/linux" -I../shared/spektr app/src/main/cpp/Bridge.cpp ../shared/spektr/Invizent.cpp \
  -o "$temp/libinvizent_spektr.so"
"$jhome/bin/java" -m jdk.compiler/com.sun.tools.javac.Main -d "$temp" \
  app/src/main/java/com/linea/messenger/spektr/SpektrNative.java spektr-check/JniCheck.java
"$jhome/bin/java" -ea -Xcheck:jni -Djava.library.path="$temp" -cp "$temp" JniCheck
"$jhome/bin/java" -ea -Xcheck:jni -Djava.library.path="$temp/empty" -cp "$temp" JniCheck absent
