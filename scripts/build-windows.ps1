[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$PackageVersion,

    [Parameter(Mandatory = $true)]
    [string]$WorkDir,

    [Parameter(Mandatory = $true)]
    [string]$OutputDir,

    [string]$MileAria2Ref = "main",

    [string]$PackageName = "",

    [string]$Configuration = "Release",

    [string]$Platform = "x64"
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

# release tag 和包版本是两件事：把 v1.0.0 写进 Aria2ConfigVersion.cmake 会让
# find_package(Aria2 1.x) 永远失败（CMake 的版本比较不认前导 v）。
if ($PackageVersion -notmatch '^[0-9]+\.[0-9]+\.[0-9]+$') {
    throw "PackageVersion 必须是 1.37.0 这种纯数字格式，收到: $PackageVersion"
}
$VersionMajor = $PackageVersion.Split('.')[0]

if ([string]::IsNullOrWhiteSpace($PackageName)) {
    $PackageName = "aria2-minimal-$PackageVersion-windows-$Platform-msvc-mt"
}

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$repoRoot = Resolve-Path (Join-Path $scriptDir "..")

$mileAria2RepoUrl = if ($env:MILE_ARIA2_REPO_URL) {
    $env:MILE_ARIA2_REPO_URL
} else {
    "https://github.com/ProjectMile/Mile.Aria2.git"
}

$mileAria2LocalSource = if ($env:MILE_ARIA2_SOURCE_DIR) {
    $env:MILE_ARIA2_SOURCE_DIR
} else {
    Join-Path $repoRoot "Mile.Aria2"
}

$sourceOrigin = $mileAria2RepoUrl
$isLocalSource = $false
if (Test-Path (Join-Path $mileAria2LocalSource ".git")) {
    $sourceOrigin = $mileAria2LocalSource
    $isLocalSource = $true
}

$sourceDir = Join-Path $WorkDir "Mile.Aria2-source"
$packageDir = Join-Path $OutputDir $PackageName

New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null
New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null
if (Test-Path $sourceDir) { Remove-Item -Recurse -Force $sourceDir }
if (Test-Path $packageDir) { Remove-Item -Recurse -Force $packageDir }

Write-Host "==> Cloning Mile.Aria2 from $sourceOrigin ($MileAria2Ref)"
if ($MileAria2Ref -match '^[0-9a-f]{40}$') {
    # 支持直接钉 commit：--branch 不认 SHA
    git clone --filter=blob:none $sourceOrigin $sourceDir
    git -C $sourceDir checkout --detach $MileAria2Ref
}
elseif ($isLocalSource) {
    git clone --branch $MileAria2Ref $sourceOrigin $sourceDir
}
else {
    git clone --depth 1 --branch $MileAria2Ref $sourceOrigin $sourceDir
}

$upstreamCommit = (& git -C $sourceDir rev-parse HEAD).Trim()
Write-Host "    上游 commit: $upstreamCommit"

$utf8NoBom = [System.Text.UTF8Encoding]::new($false)

# ---------------------------------------------------------------------------
# 1) config.h：关掉非 HTTP 功能
# ---------------------------------------------------------------------------
$configPath = Join-Path $sourceDir "Mile.Aria2.Library\config.h"
$configContent = Get-Content -Raw $configPath
$configReplacements = [ordered]@{
    "#define ENABLE_BITTORRENT 1"      = "/* #undef ENABLE_BITTORRENT */"
    "#define ENABLE_METALINK 1"        = "/* #undef ENABLE_METALINK */"
    "#define ENABLE_WEBSOCKET 1"       = "/* #undef ENABLE_WEBSOCKET */"
    "#define ENABLE_XML_RPC 1"         = "/* #undef ENABLE_XML_RPC */"
    "#define HAVE_LIBEXPAT 1"          = "/* #undef HAVE_LIBEXPAT */"
    "#define HAVE_LIBSSH2 1"           = "/* #undef HAVE_LIBSSH2 */"
    "#define HAVE_SQLITE3 1"           = "/* #undef HAVE_SQLITE3 */"
    "#define HAVE_SQLITE3_OPEN_V2 1"   = "/* #undef HAVE_SQLITE3_OPEN_V2 */"
}
foreach ($entry in $configReplacements.GetEnumerator()) {
    if (-not $configContent.Contains($entry.Key)) {
        throw "config.h 里找不到期望的定义「$($entry.Key)」。上游改动了 config.h，补丁会静默失效，请更新脚本。"
    }
    $configContent = $configContent.Replace($entry.Key, $entry.Value)
}
[System.IO.File]::WriteAllText($configPath, $configContent, $utf8NoBom)

# ---------------------------------------------------------------------------
# 2) 依赖 props：只留 zlib
# ---------------------------------------------------------------------------
$dependenciesPropsPath = Join-Path $sourceDir "Mile.Aria2.Dependencies\Mile.Aria2.Dependencies.props"
$dependenciesContent = Get-Content -Raw $dependenciesPropsPath
$oldDeps = "libexpatMT.lib;libssh2.lib;sqlite3.lib;zlib.lib;%(AdditionalDependencies)"
$newDeps = "zlib.lib;%(AdditionalDependencies)"
if (-not $dependenciesContent.Contains($oldDeps)) {
    throw "依赖列表里找不到期望的字符串，上游可能改了依赖，补丁会失效。"
}
[System.IO.File]::WriteAllText(
    $dependenciesPropsPath,
    $dependenciesContent.Replace($oldDeps, $newDeps),
    $utf8NoBom)

# ---------------------------------------------------------------------------
# 3) vcxproj：去掉用不到的源文件（BT/SSH/SQLite/WebSocket…）
# ---------------------------------------------------------------------------
$vcxprojPath = Join-Path $sourceDir "Mile.Aria2.Library\Mile.Aria2.Library.vcxproj"
[xml]$vcxprojXml = Get-Content $vcxprojPath

$wslayImportRemoved = 0
$wsns = 'http://schemas.microsoft.com/developer/msbuild/2003'
$nsManager = [System.Xml.XmlNamespaceManager]::new($vcxprojXml.NameTable)
$nsManager.AddNamespace('msb', $wsns)
$importNodes = @($vcxprojXml.SelectNodes('//msb:Import', $nsManager))
foreach ($importNode in $importNodes) {
    if ($importNode.Project -and $importNode.Project -like '*Mile.Aria2.Wslay*') {
        [void]$importNode.ParentNode.RemoveChild($importNode)
        $wslayImportRemoved++
    }
}
if ($wslayImportRemoved -eq 0) {
    throw "没有找到 wslay 的 Import 节点，vcxproj 结构和脚本假设不一致。"
}

$excludedCompilePatterns = @(
    "alloca.c",
    "AbstractBtMessage.cc",
    "ActivePeerConnectionCommand.cc",
    "AnnounceList.cc",
    "AnnounceTier.cc",
    "bittorrent_helper.cc",
    "Bt*.cc",
    "DefaultBt*.cc",
    "DefaultExtensionMessageFactory.cc",
    "DefaultPeerStorage.cc",
    "DHT*.cc",
    "ExpatXmlParser.cc",
    "HandshakeExtensionMessage.cc",
    "IndexBtMessage*.cc",
    "InitiatorMSEHandshakeCommand.cc",
    "Lpd*.cc",
    "magnet.cc",
    "main.cc",
    "metalink_helper.cc",
    "Metalink*.cc",
    "MSEHandshake.cc",
    "NameResolveCommand.cc",
    "Peer*.cc",
    "PeerInteractionCommand.cc",
    "PeerReceiveHandshakeCommand.cc",
    "RangeBtMessage*.cc",
    "ReceiverMSEHandshakeCommand.cc",
    "Sftp*.cc",
    "SimpleBtMessage.cc",
    "Sqlite3CookieParser*.cc",
    "SSHSession.cc",
    "TorrentAttribute.cc",
    "TrackerWatcherCommand.cc",
    "UDPTracker*.cc",
    "UTMetadata*.cc",
    "UTPexExtensionMessage.cc",
    "WebSocket*.cc",
    "Xml*.cc",
    "ZeroBtMessage.cc"
)

$requiredCompileFiles = @(
    "DefaultBtProgressInfoFile.cc",
    "MetalinkHttpEntry.cc",
    "PeerStat.cc",
    "XmlRpcRequestParserController.cc"
)

$compileNodes = @($vcxprojXml.SelectNodes('//msb:ClCompile[@Include]', $nsManager))
$removed = 0
foreach ($node in $compileNodes) {
    $includePath = [string]$node.Include
    $fileName = [System.IO.Path]::GetFileName($includePath)
    if ($requiredCompileFiles -contains $fileName) { continue }
    foreach ($pattern in $excludedCompilePatterns) {
        if ($includePath -like $pattern) {
            [void]$node.ParentNode.RemoveChild($node)
            $removed++
            break
        }
    }
}
if ($removed -lt 20) {
    throw "只移除了 $removed 个源文件，明显少于预期（>20）。vcxproj 结构可能变了，请检查排除规则。"
}

# ---------------------------------------------------------------------------
# 4) Release 配置：关掉调试信息、开体积相关优化
#    这部分必须放在文件末尾，ItemDefinitionGroup 后出现的会覆盖前面的设置。
# ---------------------------------------------------------------------------
$itemDefXml = @"
  <ItemDefinitionGroup Condition="'`$(Configuration)'=='$Configuration'">
    <ClCompile>
      <DebugInformationFormat>None</DebugInformationFormat>
      <Optimization>MaxSpeed</Optimization>
      <FunctionLevelLinking>true</FunctionLevelLinking>
      <IntrinsicFunctions>true</IntrinsicFunctions>
      <StringPooling>true</StringPooling>
    </ClCompile>
  </ItemDefinitionGroup>
</Project>
"@

$vcxprojText = $vcxprojXml.OuterXml
if (-not $vcxprojText.TrimEnd().EndsWith("</Project>")) {
    throw "vcxproj 结构异常：结尾不是 </Project>"
}
$vcxprojText = $vcxprojText.TrimEnd()
$vcxprojText = $vcxprojText.Substring(0, $vcxprojText.Length - "</Project>".Length) + $itemDefXml
[System.IO.File]::WriteAllText($vcxprojPath, $vcxprojText, $utf8NoBom)

$projectPath = Join-Path $sourceDir "Mile.Aria2.Library\Mile.Aria2.Library.vcxproj"
Write-Host "==> msbuild $projectPath"
& msbuild $projectPath /m /restore "/p:Configuration=$Configuration" "/p:Platform=$Platform" /p:PreferredToolArchitecture=x64
if ($LASTEXITCODE -ne 0) { throw "msbuild 失败（退出码 $LASTEXITCODE）" }

$builtLibraryPath = Join-Path $sourceDir "Output\Binaries\$Configuration\$Platform\Mile.Aria2.Library.lib"
if (-not (Test-Path $builtLibraryPath)) {
    throw "没有生成 Mile.Aria2.Library.lib（$builtLibraryPath）"
}

$zlibPath = Join-Path $sourceDir "Mile.Aria2.Dependencies\Lib\$Platform\zlib.lib"
if (-not (Test-Path $zlibPath)) {
    throw "没有找到随仓库附带的 zlib（$zlibPath）"
}

# ---------------------------------------------------------------------------
# 5) 打包
# ---------------------------------------------------------------------------
New-Item -ItemType Directory -Force -Path (Join-Path $packageDir "include\aria2") | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $packageDir "lib") | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $packageDir "cmake") | Out-Null

$finalLib = Join-Path $packageDir "lib\aria2.lib"
Copy-Item (Join-Path $sourceDir "Mile.Aria2.Library\Include\aria2\aria2.h") (Join-Path $packageDir "include\aria2\aria2.h")
Copy-Item $builtLibraryPath $finalLib
Copy-Item $zlibPath (Join-Path $packageDir "lib\zlib.lib")
Copy-Item (Join-Path $sourceDir "License.md") (Join-Path $packageDir "LICENSE.Mile.Aria2.md")

$sizeBefore = (Get-Item $finalLib).Length
Write-Host ("    aria2.lib: {0:N0} KiB" -f ($sizeBefore / 1KB))

# 二次保险：/Zi 关掉之后通常已经很小，但如果上游覆盖了设置，这里还能救回来。
$llvmObjcopy = Get-ChildItem -Path "${env:ProgramFiles}\Microsoft Visual Studio" `
    -Filter llvm-objcopy.exe -Recurse -ErrorAction SilentlyContinue |
    Select-Object -First 1
if ($llvmObjcopy) {
    # 走 cmd /c：PowerShell 直接把原生 stderr 重定向到 $null 会触发
    # "StandardErrorEncoding is only supported when standard error is redirected"
    $stripCmd = '"{0}" --strip-debug "{1}"' -f $llvmObjcopy.FullName, $finalLib
    & cmd /c $stripCmd 2>&1 | Out-Null
    $sizeAfter = (Get-Item $finalLib).Length
    Write-Host ("    llvm-objcopy --strip-debug: {0:N0} KiB -> {1:N0} KiB" -f ($sizeBefore / 1KB), ($sizeAfter / 1KB))
}
else {
    Write-Host "    未找到 llvm-objcopy，跳过额外的 strip"
}

# ---------------------------------------------------------------------------
# 6) 断言：静态库必须是 /MT（LIBCMT），不能混 /MD（MSVCRT）
# ---------------------------------------------------------------------------
$dumpbin = Get-ChildItem -Path "${env:ProgramFiles}\Microsoft Visual Studio" `
    -Filter dumpbin.exe -Recurse -ErrorAction SilentlyContinue |
    Where-Object { $_.FullName -like "*Hostx64\x64*" } |
    Select-Object -First 1
if ($dumpbin) {
    $directives = (& $dumpbin.FullName /nologo /directives $finalLib 2>&1) -join "`n"
    if ($directives -match "MSVCRT") {
        throw "aria2.lib 里出现了 MSVCRT（/MD），与 /MT 声明不一致。"
    }
    if ($directives -notmatch "LIBCMT") {
        throw "aria2.lib 里没有 LIBCMT，未链接静态 CRT。"
    }
    Write-Host "    OK: aria2.lib 使用静态 CRT（LIBCMT）"
}
else {
    Write-Warning "未找到 dumpbin，跳过 /MT 断言"
}

# ---------------------------------------------------------------------------
# 7) CMake 包
# ---------------------------------------------------------------------------
$configFilePath = Join-Path $packageDir "cmake\Aria2Config.cmake"
$configVersionFilePath = Join-Path $packageDir "cmake\Aria2ConfigVersion.cmake"

$configFileContent = @'
get_filename_component(_ARIA2_PREFIX "${CMAKE_CURRENT_LIST_DIR}/.." ABSOLUTE)

if(NOT TARGET Aria2::aria2)
  add_library(Aria2::aria2 STATIC IMPORTED)
  set_target_properties(Aria2::aria2 PROPERTIES
    IMPORTED_LOCATION "${_ARIA2_PREFIX}/lib/aria2.lib"
    IMPORTED_LINK_INTERFACE_LANGUAGES "CXX"
    INTERFACE_INCLUDE_DIRECTORIES "${_ARIA2_PREFIX}/include"
    INTERFACE_LINK_LIBRARIES
      "${_ARIA2_PREFIX}/lib/zlib.lib;Advapi32;Crypt32;Iphlpapi;Secur32;User32;Ws2_32")
endif()

# 本包是用 /MT 编的，消费者若用 /MD 会 LNK2038。提前提醒一句。
if(MSVC AND NOT ARIA2_ALLOW_DYNAMIC_CRT)
  if(NOT CMAKE_MSVC_RUNTIME_LIBRARY MATCHES "^MultiThreaded")
    message(WARNING
      "[aria2] 本包用静态 CRT（/MT）编译，请设置 CMAKE_MSVC_RUNTIME_LIBRARY 为\n"
      "        \"MultiThreaded$<$<CONFIG:Debug>:Debug>\"（并确保 CMP0091 为 NEW），\n"
      "        否则链接会报 LNK2038。设置 ARIA2_ALLOW_DYNAMIC_CRT=ON 可关闭此提示。")
  endif()
endif()

unset(_ARIA2_PREFIX)
'@

$configVersionFileContent = @"
set(PACKAGE_VERSION "$PackageVersion")

# SameMajorVersion 语义：同一大版本内兼容，跨大版本不兼容。
if(PACKAGE_VERSION VERSION_LESS PACKAGE_FIND_VERSION)
  set(PACKAGE_VERSION_COMPATIBLE FALSE)
elseif(PACKAGE_FIND_VERSION_MAJOR STREQUAL "$VersionMajor")
  set(PACKAGE_VERSION_COMPATIBLE TRUE)
  if(PACKAGE_FIND_VERSION VERSION_EQUAL PACKAGE_VERSION)
    set(PACKAGE_VERSION_EXACT TRUE)
  endif()
else()
  set(PACKAGE_VERSION_COMPATIBLE FALSE)
endif()
"@

[System.IO.File]::WriteAllText($configFilePath, $configFileContent, $utf8NoBom)
[System.IO.File]::WriteAllText($configVersionFilePath, $configVersionFileContent, $utf8NoBom)

# ---------------------------------------------------------------------------
# 8) 元数据
# ---------------------------------------------------------------------------
$libHash = (Get-FileHash -Algorithm SHA256 $finalLib).Hash.ToLower()
$libSize = (Get-Item $finalLib).Length
$msbuildVersion = (& msbuild -version 2>$null | Select-Object -Last 1)
# TLS 后端：Mile.Aria2 默认用 Windows 原生 Schannel（WinTLS），
# 与 Linux(OpenSSL) / macOS(AppleTLS) 不同；证书走系统存储，--ca-certificate 会被忽略。
$tlsRawConfig = Get-Content -Raw (Join-Path $sourceDir "Mile.Aria2.Library\config.h")
$tlsBackend = if ($tlsRawConfig -match '(?m)^#define HAVE_WINTLS 1') {
    "WinTLS/SChannel (system certificate store; --ca-certificate is ignored)"
}
elseif ($tlsRawConfig -match '(?m)^#define HAVE_OPENSSL 1') {
    "OpenSSL (system)"
}
elseif ($tlsRawConfig -match '(?m)^#define HAVE_LIBGNUTLS 1') {
    "GnuTLS (system)"
}
else {
    "unknown"
}

$metadata = @"
package          : $PackageName
package-version  : $PackageVersion
platform         : windows-$Platform-msvc-mt
built-at         : $([DateTime]::UtcNow.ToString("yyyy-MM-ddTHH:mm:ssZ"))

upstream         : Mile.Aria2 $MileAria2Ref
upstream-url     : https://github.com/ProjectMile/Mile.Aria2
upstream-commit  : $upstreamCommit

toolset          : $msbuildVersion
runtime          : /MT (static CRT, LIBCMT)
aria2.lib sha256 : $libHash
aria2.lib bytes  : $libSize

features         : HTTP/HTTPS only
  - disabled     : bittorrent, metalink, websocket, xml-rpc, sftp/libssh2,
                   sqlite cookie db, expat/libxml2, c-ares
  - tls          : $tlsBackend
  - zlib         : bundled static zlib.lib

dns              : system resolver via getaddrinfo (no c-ares)
                   -> hostname resolution follows the Windows DNS Client,
                      NRPT policies and system-level DoH
"@
[System.IO.File]::WriteAllText((Join-Path $packageDir "METADATA.txt"), $metadata, $utf8NoBom)

Write-Host "==> 包已生成: $packageDir"
