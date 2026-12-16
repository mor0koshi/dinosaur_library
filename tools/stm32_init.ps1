# CubeMX生成直後のプロジェクトに loop.c/.h と dinosaur_library を組み込む (Windows 用)
# 使い方: プロジェクトフォルダで  ..\dinosaur_library\tools\stm32_init.bat
# (stm32_init.sh の Windows 版。やることは同じ)
$ErrorActionPreference = 'Stop'

$proj = (Get-Location).Path
$MAIN = Join-Path $proj 'Core/Src/main.c'
$CM   = Join-Path $proj 'CMakeLists.txt'
if (-not ((Test-Path $MAIN) -and (Test-Path $CM))) {
    Write-Host 'プロジェクトフォルダで実行してください'
    exit 1
}

# ファイルは UTF-8 (BOM なし) で読み書きし、改行コード (CRLF / LF) は元のファイルに合わせる
$utf8 = New-Object System.Text.UTF8Encoding($false)

function Read-Text($path) { [System.IO.File]::ReadAllText($path, $utf8) }
function Write-Text($path, $text) { [System.IO.File]::WriteAllText($path, $text, $utf8) }

# $pattern (正規表現) に最初に合う行のすぐ下に $insert を入れる
function Add-After($text, $pattern, $insert) {
    $nl = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
    $lines = [System.Collections.Generic.List[string]]($text -split "`r?`n")
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match $pattern) {
            $lines.InsertRange($i + 1, [string[]]($insert -split "`n"))
            return ($lines -join $nl)
        }
    }
    Write-Host "注意: 「$pattern」の行が見つからないので、追加できませんでした: $insert"
    return $text
}

# dinosaur_library をプロジェクトの1つ上のフォルダに用意する(なければ GitHub から取ってくる)
$LIB_URL = 'https://github.com/mor0koshi/dinosaur_library.git'
$LIB_DIR = Join-Path (Split-Path $proj -Parent) 'dinosaur_library'
if (Test-Path (Join-Path $LIB_DIR 'CMakeLists.txt')) {
    Write-Host "dinosaur_library: もうあります ($LIB_DIR)"
} else {
    Write-Host 'dinosaur_library: GitHub から取ってきます'
    git clone $LIB_URL $LIB_DIR
    if ($LASTEXITCODE -ne 0) { Write-Host 'git clone に失敗しました'; exit 1 }
}

# loop.h / loop.c を作る(既にあれば作らない)
$loopH = Join-Path $proj 'Core/Inc/loop.h'
if (-not (Test-Path $loopH)) {
    Write-Text $loopH ((
        '#ifndef LOOP_H',
        '#define LOOP_H',
        '',
        '#include "main.h"',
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
    Write-Text $loopC ((
        '#include "loop.h"',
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
$t = Read-Text $MAIN
if (-not $t.Contains('#include "loop.h"')) { $t = Add-After $t 'USER CODE BEGIN Includes' "#include `"dinosaur_library.h`"`n#include `"loop.h`"" }
if (-not $t.Contains('setup();'))          { $t = Add-After $t 'USER CODE BEGIN 2 \*/' '  setup();' }
if (-not $t.Contains('loop();'))           { $t = Add-After $t 'USER CODE BEGIN 3 \*/' '    loop();' }
Write-Text $MAIN $t

# CMakeLists.txt
$t = Read-Text $CM
if (-not $t.Contains('Core/Src/loop.c'))                    { $t = Add-After $t '# Add user sources here' '    Core/Src/loop.c' }
if (-not $t.Contains('dinosaur_library dinosaur_library'))  { $t = Add-After $t 'add_subdirectory\(cmake/stm32cubemx\)' 'add_subdirectory(../dinosaur_library dinosaur_library)' }
if ($t -notmatch '(?m)^\s*dinosaur_library\s*$')            { $t = Add-After $t '^\s*stm32cubemx\s*$' '    dinosaur_library' }
Write-Text $CM $t

Write-Host '完了: CMake: Delete Cache and Reconfigure してからビルドしてください'
