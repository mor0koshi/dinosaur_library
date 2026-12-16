#!/bin/bash
# CubeMX生成直後のプロジェクトに loop.c/.h と dinosaur_library を組み込む
# 使い方: プロジェクトフォルダで  bash ../dinosaur_library/tools/stm32_init.sh
# Windows では stm32_init.bat を使う(中身は stm32_init.ps1)
set -e
MAIN=Core/Src/main.c
CM=CMakeLists.txt
[ -f "$MAIN" ] && [ -f "$CM" ] || { echo "プロジェクトフォルダで実行してください"; exit 1; }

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

void setup(void);
void loop(void);

#endif
H
[ -f Core/Src/loop.c ] || cat > Core/Src/loop.c <<'C'
#include "loop.h"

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
grep -q '#include "loop.h"' $MAIN || sed -i '/USER CODE BEGIN Includes/a\#include "dinosaur_library.h"\n#include "loop.h"' $MAIN
grep -q 'setup();' $MAIN || sed -i '/USER CODE BEGIN 2 \*\//a\  setup();' $MAIN
grep -q 'loop();'  $MAIN || sed -i '/USER CODE BEGIN 3 \*\//a\    loop();' $MAIN

# CMakeLists.txt
grep -q 'Core/Src/loop.c' $CM || sed -i '/# Add user sources here/a\    Core/Src/loop.c' $CM
grep -q 'dinosaur_library dinosaur_library' $CM || sed -i '/add_subdirectory(cmake\/stm32cubemx)/a\add_subdirectory(../dinosaur_library dinosaur_library)' $CM
grep -q '^\s*dinosaur_library\s*$' $CM || sed -i '/^\s*stm32cubemx\s*$/a\    dinosaur_library' $CM

echo "完了: CMake: Delete Cache and Reconfigure してからビルドしてください"
