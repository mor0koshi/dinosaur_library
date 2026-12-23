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

// tim.h や usart.h がないプロジェクトで htim1 や huart2 などを使うときは、ここに書く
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

# CubeMX の「周辺機能ごとに .c/.h を分ける」設定がオンなら、usart.h・can.h・tim.h などを loop.c で include する
# (CubeMX が作ったヘッダー = MX_○○_Init があるもの。そのうち、huart2 などのハンドルが入っているものだけ)
for h in Core/Inc/*.h; do
  grep -qE '^\s*void\s+MX_\w+_Init\(void\);' "$h" && grep -qE '^\s*extern\s+\w+_HandleTypeDef\s+\w+;' "$h" || continue
  h=${h##*/}
  grep -qE "^\s*#\s*include\s+\"$h\"" Core/Src/loop.c && continue
  add_after Core/Src/loop.c '^\s*#\s*include' "#include \"$h\"" last
  echo "loop.c: #include \"$h\" を足しました"
done

# printf の文字を PC につながった UART に送る __io_putchar を loop.c に足す
# どの UART かは、.ioc の TX ピンに付いたラベル (Nucleo なら USART_TX / VCP_TX / STLK_RX など) で決める。
# ラベルがなければ、SBUS (100000bps) 以外の UART が 1 つだけのときにそれを使う。決められなければ足さない
find_printf_uart() {
  cat ./*.ioc 2>/dev/null | awk '
    { sub(/\r$/, ""); i = index($0, "="); key = substr($0, 1, i - 1); val = substr($0, i + 1) }
    key ~ /^P.*\.Signal$/ && val ~ /^(LP)?US?ART[0-9]+_TX$/ {
      sub(/\.Signal$/, "", key); sub(/_TX$/, "", val); pin[++n] = key; uart[n] = val
    }
    key ~ /^P.*\.GPIO_Label$/ && val ~ /USART_TX|VCP|STLK|STLINK/ { sub(/\.GPIO_Label$/, "", key); pc[key] = 1 }
    key ~ /^(LP)?US?ART[0-9]+\.BaudRate$/ { sub(/\.BaudRate$/, "", key); baud[key] = val }
    END {
      for (i = 1; i <= n; i++) if (pin[i] in pc) { print uart[i]; exit }
      for (i = 1; i <= n; i++) if (baud[uart[i]] != 100000) { c++; u = uart[i] }
      if (c == 1) print u
    }'
}
if grep -qE '^\s*int\s+(__io_putchar|_write)\s*\(' Core/Src/*.c; then
  echo "printf: 出力先 (__io_putchar か _write) はもうあります"
else
  UART=$(find_printf_uart)
  HUART=h$(echo "$UART" | tr 'A-Z' 'a-z' | sed 's/^usart/uart/')   # USART2 → huart2、LPUART1 → hlpuart1
  if [ -n "$UART" ] && grep -qE "^\s*UART_HandleTypeDef\s+$HUART;" Core/Src/*.c; then
    # usart.h にハンドルがあれば extern はいらない
    EXTERN="extern UART_HandleTypeDef $HUART;\n"
    if grep -qsE "^\s*extern\s+UART_HandleTypeDef\s+$HUART;" Core/Inc/usart.h; then EXTERN=; fi
    add_after Core/Src/loop.c '^\s*#\s*include' "#include <stdio.h>\n\n// printf -> $UART\n${EXTERN}int __io_putchar(int ch)\n{\n  HAL_UART_Transmit(&$HUART, (uint8_t *)&ch, 1, 10);\n  return ch;\n}" last
    echo "printf: $UART ($HUART) に出します"
  else
    echo "注意: printf を出す UART を決められませんでした。README の「準備 3」を見て、loop.c に __io_putchar を書いてください"
  fi
fi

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
