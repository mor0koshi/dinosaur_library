#!/bin/bash
# CubeMX生成直後のプロジェクトに loop.c/.h と dinosaur_library を組み込む
# 使い方: プロジェクトフォルダで  bash ../dinosaur_library/tools/stm32_init.sh
# Windows では stm32_init.bat を使う(中身は stm32_init.ps1。やることは同じ)
set -e
MAIN=Core/Src/main.c
CM=CMakeLists.txt
if [ ! -f "$MAIN" ] || [ ! -f "$CM" ]; then
  echo "エラー: Core/Src/main.c と CMakeLists.txt が見つかりません。"
  echo "CubeMX で Toolchain を CMake にして作ったプロジェクトのフォルダで実行してください。"
  exit 1
fi

# $1 のファイルで、$2 (正規表現) に合う行のすぐ下に $3 を入れる ($3 の \n は改行)
# $4 が last なら最後に合う行、
# $4 が close なら最初に合う行で開いた「(」が閉じる行 (1 行で閉じていればその行)、
# それ以外は最初に合う行の下に入れる
# 改行コード (CRLF / LF) は、その行に合わせる
add_after() {
  local f=$1 re=$2 txt=$3 which=${4:-first} n
  if [ "$which" = last ]; then
    n=$(grep -nE "$re" "$f" | tail -n 1 | cut -d: -f1)
  else
    n=$(grep -nE "$re" "$f" | head -n 1 | cut -d: -f1)
  fi
  if [ -z "$n" ]; then
    echo "注意: $f に「$re」の行が見つからないので、追加できませんでした: $txt"
    return 0
  fi
  if [ "$which" = close ]; then
    # 見つけた行から ( と ) の数を数えて、0 に戻った行を探す (# から後ろはコメントなので数えない)
    n=$(awk -v s="$n" '
      NR < s { next }
      {
        line = $0
        sub(/#.*/, "", line)
        o = gsub(/\(/, "(", line)
        depth += o - gsub(/\)/, ")", line)
        if (o > 0) opened = 1
        if (opened && depth <= 0) { print NR; exit }
      }' "$f")
    if [ -z "$n" ]; then
      echo "注意: $f の「$re」の行の閉じかっこ「)」が見つからないので、追加できませんでした: $txt"
      return 0
    fi
  fi
  awk -v n="$n" -v txt="$txt" '
    { print }
    NR == n {
      cr = (/\r$/) ? "\r" : ""
      k = split(txt, a, "\n")
      for (i = 1; i <= k; i++) print a[i] cr
    }' "$f" > "$f.tmp"
  cat "$f.tmp" > "$f"
  rm -f "$f.tmp"
}

# dinosaur_library をプロジェクトの1つ上のフォルダに用意する(なければ GitHub から取ってくる)
LIB_URL=https://github.com/mor0koshi/dinosaur_library.git
LIB_DIR="$(cd .. && pwd)/dinosaur_library"
if [ -f "$LIB_DIR/CMakeLists.txt" ]; then
  echo "dinosaur_library: もうあります ($LIB_DIR)"
else
  echo "dinosaur_library: GitHub から取ってきます"
  git clone "$LIB_URL" "$LIB_DIR"
fi

# loop.h / loop.c を作る(既にあれば作らない)
[ -f Core/Inc/loop.h ] || cat > Core/Inc/loop.h <<'H'
#ifndef LOOP_H
#define LOOP_H

#include "main.h"
#include "dinosaur_library.h"

void setup(void);
void loop(void);

#endif
H
[ -f Core/Src/loop.c ] || cat > Core/Src/loop.c <<'C'
#include "loop.h"

// main.c で作られた htim1 や huart2 などを使うときは、ここに書く
// 例: extern TIM_HandleTypeDef htim1;

void setup(void)
{
  // Initialization code here
}

void loop(void)
{
  // Main loop code here
}
C

# main.c(USER CODE の中だけに追加するので CubeMX 再生成でも消えない)
# loop.h → dinosaur_library.h の順に Includes の下へ入れるので、上から dinosaur_library.h, loop.h の順になる
grep -q '#include "loop.h"' "$MAIN"             || add_after "$MAIN" 'USER CODE BEGIN Includes' '#include "loop.h"'
grep -q '#include "dinosaur_library.h"' "$MAIN" || add_after "$MAIN" 'USER CODE BEGIN Includes' '#include "dinosaur_library.h"'
grep -qE '(^|[^A-Za-z0-9_])setup\(\);' "$MAIN" || add_after "$MAIN" 'USER CODE BEGIN 2 \*/' '  setup();'
# BEGIN 3 が2つあるファイルもあるので、END 3 に近い最後のほうに入れる
grep -qE '(^|[^A-Za-z0-9_])loop\(\);' "$MAIN"  || add_after "$MAIN" 'USER CODE BEGIN 3 \*/' '    loop();' last

# CMakeLists.txt
grep -q 'Core/Src/loop.c' "$CM"                   || add_after "$CM" '# Add user sources here' '    Core/Src/loop.c'
grep -q 'dinosaur_library dinosaur_library' "$CM" || add_after "$CM" 'add_subdirectory\(cmake/stm32cubemx\)' 'add_subdirectory(../dinosaur_library dinosaur_library)'
grep -qE '^\s*dinosaur_library\s*$' "$CM"         || add_after "$CM" '^\s*stm32cubemx\s*$' '    dinosaur_library'
# printf で小数 (%f) を表示できるようにする (sbus_stick などが float を返すため)
grep -q '_printf_float' "$CM"                     || add_after "$CM" '^target_link_libraries\(\$\{CMAKE_PROJECT_NAME\}' 'target_link_options(${CMAKE_PROJECT_NAME} PRIVATE -u _printf_float)  # printf %f' close

echo "完了: CMake: Delete Cache and Reconfigure してからビルドしてください"
