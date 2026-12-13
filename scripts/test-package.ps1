# 用生成的包编译一个消费者程序并跑三类测试（Windows 版）：
#   1) 本地 HTTP：确定性断言（字节数 + 内容哈希比对）
#   2) 真实域名 HTTP：验证系统解析器（getaddrinfo → Windows DNS Client）
#   3) 真实 HTTPS：验证 TLS 与 CA
#
# 用法: pwsh -File test-package.ps1 -PackageDir <dir> -WorkDir <dir>
#   -SkipNetworkTests  跳过 2/3
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$PackageDir,
    [Parameter(Mandatory = $true)][string]$WorkDir,
    [switch]$SkipNetworkTests,
    [int]$Port = 18765
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$consumerSrc = Join-Path $scriptDir "..\tests\consumer"

$buildDir = Join-Path $WorkDir "consumer-build"
$fixtureDir = Join-Path $WorkDir "fixture"

if (Test-Path $buildDir) { Remove-Item -Recurse -Force $buildDir }
if (Test-Path $fixtureDir) { Remove-Item -Recurse -Force $fixtureDir }
New-Item -ItemType Directory -Force -Path $fixtureDir | Out-Null

# 固定内容的测试文件（与 Linux 脚本相同的生成方式）
$fixturePath = Join-Path $fixtureDir "blob.bin"
$bytes = [byte[]]::new(200000)
for ($i = 0; $i -lt $bytes.Length; $i++) { $bytes[$i] = [byte](($i * 37 + 11) % 256) }
[System.IO.File]::WriteAllBytes($fixturePath, $bytes)

$python = if (Get-Command python -ErrorAction SilentlyContinue) { "python" } else { "python3" }
$server = Start-Process -FilePath $python `
    -ArgumentList "-m", "http.server", "$Port", "--bind", "127.0.0.1", "--directory", $fixtureDir `
    -PassThru -WindowStyle Hidden

# 等到真的能访问再继续
$ready = $false
for ($i = 0; $i -lt 50; $i++) {
    try {
        $resp = Invoke-WebRequest -Uri "http://127.0.0.1:$Port/blob.bin" -UseBasicParsing -TimeoutSec 2
        if ($resp.StatusCode -eq 200) { $ready = $true; break }
    }
    catch { Start-Sleep -Milliseconds 200 }
}
if (-not $ready) { throw "本地 HTTP 服务没有起来" }

try {
    Write-Host "==> 编译消费者（CMAKE_PREFIX_PATH=$PackageDir）"
    # 正斜杠：避免 Windows 路径里的反斜杠在 -D 参数里被误解析
    $prefix = $PackageDir -replace '\\', '/'
    & cmake -S $consumerSrc -B $buildDir -A x64 `
        "-DCMAKE_PREFIX_PATH=$prefix" "-DAria2_DIR=$prefix/cmake"
    if ($LASTEXITCODE -ne 0) { throw "cmake configure 失败" }
    & cmake --build $buildDir --config Release --parallel
    if ($LASTEXITCODE -ne 0) { throw "cmake build 失败" }

    $exe = Join-Path $buildDir "bin\aria2_smoke.exe"
    if (-not (Test-Path $exe)) { throw "没有生成 $exe" }

    Write-Host ""
    Write-Host "== [1/3] 本地 HTTP + 字节级断言"
    & $exe "http://127.0.0.1:$Port/blob.bin" (Join-Path $WorkDir "out-http") 200000
    if ($LASTEXITCODE -ne 0) { throw "本地 HTTP 测试失败" }

    $expected = (Get-FileHash -Algorithm SHA256 $fixturePath).Hash
    $actual = (Get-FileHash -Algorithm SHA256 (Join-Path $WorkDir "out-http\got.bin")).Hash
    if ($expected -ne $actual) { throw "下载内容与源文件不一致" }
    Write-Host "   内容一致 ✅"

    if ($SkipNetworkTests) {
        Write-Host ""
        Write-Host "== 已跳过公网测试"
        return
    }

    Write-Host ""
    Write-Host "== [2/3] 真实域名（系统解析器）"
    & $exe "http://www.baidu.com/" (Join-Path $WorkDir "out-dns")
    if ($LASTEXITCODE -ne 0) { throw "真实域名解析/下载失败" }

    Write-Host ""
    Write-Host "== [3/3] 真实 HTTPS（TLS + CA）"
    & $exe "https://www.baidu.com/" (Join-Path $WorkDir "out-tls")
    if ($LASTEXITCODE -ne 0) { throw "HTTPS 测试失败" }

    Write-Host ""
    Write-Host "全部测试通过 ✅"
}
finally {
    if ($server -and -not $server.HasExited) {
        Stop-Process -Id $server.Id -Force -ErrorAction SilentlyContinue
    }
}
