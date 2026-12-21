# CubeMX生成直後のプロジェクトに loop.c/.h と dinosaur_library を組み込む (Windows 用)
# 使い方: プロジェクトフォルダで  ..\dinosaur_library\tools\stm32_init.bat
# (stm32_init.sh の Windows 版。やることは同じ)
$ErrorActionPreference = 'Stop'

$proj = (Get-Location).Path
$MAIN = Join-Path $proj 'Core/Src/main.c'
$CM   = Join-Path $proj 'CMakeLists.txt'
if (-not ((Test-Path $MAIN) -and (Test-Path $CM))) {
    Write-Host 'エラー: Core/Src/main.c と CMakeLists.txt が見つかりません。'
    Write-Host 'CubeMX で Toolchain を CMake にして作ったプロジェクトのフォルダで実行してください。'
    exit 1
}

# ファイルは 1 バイトずつそのまま読み書きする (Latin-1)。
# UTF-8 でも Shift-JIS でも、日本語のコメントを壊さないため。
# 探す文字や足す行は英数字だけなので、これで問題ない。
$raw = [System.Text.Encoding]::GetEncoding(28591)

function Read-Text($path) { [System.IO.File]::ReadAllText($path, $raw) }
function Write-Text($path, $text) { [System.IO.File]::WriteAllText($path, $text, $raw) }
# 新しく作るファイル (loop.h / loop.c) は UTF-8 (BOM なし) で書く
function Write-New($path, $text) { [System.IO.File]::WriteAllText($path, $text, (New-Object System.Text.UTF8Encoding($false))) }

# $pattern (正規表現) に合う行のすぐ下に $insert を入れる ($insert の `n は改行)
# -Last なら最後に合う行、
# -Close なら最初に合う行で開いた「(」が閉じる行 (1 行で閉じていればその行)、
# それ以外は最初に合う行の下に入れる
# 改行コード (CRLF / LF) は元のファイルに合わせる
function Add-After($text, $pattern, $insert, [switch]$Last, [switch]$Close) {
    $nl = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
    $lines = [System.Collections.Generic.List[string]]::new()
    foreach ($l in ($text -split "`r?`n")) { $lines.Add($l) }
    $hit = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match $pattern) {
            $hit = $i
            if (-not $Last) { break }
        }
    }
    if ($hit -lt 0) {
        Write-Host "注意: 「$pattern」の行が見つからないので、追加できませんでした: $insert"
        return $text
    }
    if ($Close) {
        # 見つけた行から ( と ) の数を数えて、0 に戻った行を探す (# から後ろはコメントなので数えない)
        $start = $hit
        $hit = -1
        $depth = 0
        $opened = $false
        for ($i = $start; $i -lt $lines.Count; $i++) {
            $code = ($lines[$i] -split '#', 2)[0]
            $o = ([regex]::Matches($code, '\(')).Count
            $depth += $o - ([regex]::Matches($code, '\)')).Count
            if ($o -gt 0) { $opened = $true }
            if ($opened -and $depth -le 0) { $hit = $i; break }
        }
        if ($hit -lt 0) {
            Write-Host "注意: 「$pattern」の行の閉じかっこ「)」が見つからないので、追加できませんでした: $insert"
            return $text
        }
    }
    $lines.InsertRange($hit + 1, [string[]]($insert -split "`n"))
    return ($lines -join $nl)
}

# dinosaur_library をプロジェクトの1つ上のフォルダに用意する(なければ GitHub から取ってくる)
$LIB_URL = 'https://github.com/mor0koshi/dinosaur_library.git'
$LIB_DIR = Join-Path (Split-Path $proj -Parent) 'dinosaur_library'
if (Test-Path (Join-Path $LIB_DIR 'CMakeLists.txt')) {
    Write-Host "dinosaur_library: もうあります ($LIB_DIR)"
} else {
    Write-Host 'dinosaur_library: GitHub から取ってきます'
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
        Write-Host 'エラー: git が見つかりません。Git をインストールしてから、もう一度実行してください。'
        exit 1
    }
    git clone $LIB_URL $LIB_DIR
    if ($LASTEXITCODE -ne 0) { Write-Host 'エラー: git clone に失敗しました'; exit 1 }
}

# loop.h / loop.c を作る(既にあれば作らない)
$loopH = Join-Path $proj 'Core/Inc/loop.h'
if (-not (Test-Path $loopH)) {
    Write-New $loopH ((
        '#ifndef LOOP_H',
        '#define LOOP_H',
        '',
        '#include "main.h"',
        '#include "dinosaur_library.h"',
        '',
        'void setup(void);',
        'void loop(void);',
        '',
        '#endif',
        ''
    ) -join "`n")
}
$loopC = Join-Path $proj 'Core/Src/loop.c'
if (-not (Test-Path $loopC)) {
    Write-New $loopC ((
        '#include "loop.h"',
        '',
        '// main.c で作られた htim1 や huart2 などを使うときは、ここに書く',
        '// 例: extern TIM_HandleTypeDef htim1;',
        '',
        'void setup(void)',
        '{',
        '  // Initialization code here',
        '}',
        '',
        'void loop(void)',
        '{',
        '  // Main loop code here',
        '}',
        ''
    ) -join "`n")
}

# main.c(USER CODE の中だけに追加するので CubeMX 再生成でも消えない)
# loop.h → dinosaur_library.h の順に Includes の下へ入れるので、上から dinosaur_library.h, loop.h の順になる
$t = Read-Text $MAIN
if (-not $t.Contains('#include "loop.h"'))             { $t = Add-After $t 'USER CODE BEGIN Includes' '#include "loop.h"' }
if (-not $t.Contains('#include "dinosaur_library.h"')) { $t = Add-After $t 'USER CODE BEGIN Includes' '#include "dinosaur_library.h"' }
if ($t -notmatch '(?<![A-Za-z0-9_])setup\(\);')        { $t = Add-After $t 'USER CODE BEGIN 2 \*/' '  setup();' }
# BEGIN 3 が2つあるファイルもあるので、END 3 に近い最後のほうに入れる
if ($t -notmatch '(?<![A-Za-z0-9_])loop\(\);')         { $t = Add-After $t 'USER CODE BEGIN 3 \*/' '    loop();' -Last }
Write-Text $MAIN $t

# CMakeLists.txt
$t = Read-Text $CM
if (-not $t.Contains('Core/Src/loop.c'))                   { $t = Add-After $t '# Add user sources here' '    Core/Src/loop.c' }
if (-not $t.Contains('dinosaur_library dinosaur_library')) { $t = Add-After $t 'add_subdirectory\(cmake/stm32cubemx\)' 'add_subdirectory(../dinosaur_library dinosaur_library)' }
if ($t -notmatch '(?m)^\s*dinosaur_library\s*$')           { $t = Add-After $t '^\s*stm32cubemx\s*$' '    dinosaur_library' }
# printf で小数 (%f) を表示できるようにする (sbus_stick などが float を返すため)
if (-not $t.Contains('_printf_float'))                     { $t = Add-After $t '^target_link_libraries\(\$\{CMAKE_PROJECT_NAME\}' 'target_link_options(${CMAKE_PROJECT_NAME} PRIVATE -u _printf_float)  # printf %f' -Close }
Write-Text $CM $t

Write-Host '完了: CMake: Delete Cache and Reconfigure してからビルドしてください'
