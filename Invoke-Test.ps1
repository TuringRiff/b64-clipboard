#Requires -Version 5.1

<#
.SYNOPSIS
    在 Windows PowerShell 5.1 和 PowerShell 7 上分别跑一遍 b64.Tests.ps1。

.DESCRIPTION
    脚本要在两个 PowerShell 上都能用，所以测试也在两边各跑一次。
    找不到某个 host 就跳过它，不算失败。

.PARAMETER Host51
    Windows PowerShell 5.1 的路径。

.PARAMETER Host7
    PowerShell 7 的路径。留空则自动探测。

.EXAMPLE
    .\Invoke-Test.ps1
#>

[CmdletBinding()]
[OutputType([psobject])]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute(
    'PSAvoidUsingWriteHost', '',
    Justification = '分隔各 host 的横幅属于给人看的控制台输出，不应混进对象管道')]
param(
    [Parameter()]
    [string]$Host51 = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe",

    [Parameter()]
    [string]$Host7 = (Get-Command pwsh -ErrorAction SilentlyContinue).Source
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

$testFile = Join-Path $PSScriptRoot 'b64.Tests.ps1'
if (-not (Test-Path -LiteralPath $testFile)) {
    throw "找不到测试文件：$testFile"
}

# Pester 5+ 可能装在不在 PSModulePath 里的用户目录下（例如 Documents 被重定向到别的盘），
# 所以按路径显式导入，不依赖模块自动发现。
$bootstrap = @'
param([string]$TestFile)
$ErrorActionPreference = 'Stop'

$pester = Get-Module -ListAvailable Pester |
    Where-Object { $_.Version.Major -ge 5 } |
    Sort-Object Version -Descending |
    Select-Object -First 1

if (-not $pester) {
    $roots = @(
        (Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'WindowsPowerShell\Modules\Pester')
        (Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'PowerShell\Modules\Pester')
    )
    foreach ($root in $roots) {
        if (-not (Test-Path -LiteralPath $root)) { continue }
        $found = Get-ChildItem -LiteralPath $root -Directory |
            Where-Object { [version]$_.Name -ge [version]'5.0.0' } |
            Sort-Object { [version]$_.Name } -Descending |
            Select-Object -First 1
        if ($found) {
            Import-Module (Join-Path $found.FullName 'Pester.psd1') -Force
            break
        }
    }
} else {
    Import-Module $pester.Path -Force
}

if (-not (Get-Module Pester)) { throw '未找到 Pester 5+，请先 Install-Module Pester -MinimumVersion 5.0.0' }

$config = New-PesterConfiguration
$config.Run.Path = $TestFile
$config.Run.PassThru = $true
$config.Output.Verbosity = 'Detailed'
$result = Invoke-Pester -Configuration $config

"PESTER_SUMMARY total=$($result.TotalCount) passed=$($result.PassedCount) failed=$($result.FailedCount) skipped=$($result.SkippedCount)"
exit $result.FailedCount
'@

$bootstrapFile = Join-Path ([System.IO.Path]::GetTempPath()) "b64-pester-bootstrap-$PID.ps1"
[System.IO.File]::WriteAllText($bootstrapFile, $bootstrap, (New-Object System.Text.UTF8Encoding $true))

$targets = @(
    [pscustomobject]@{ Name = 'Windows PowerShell 5.1'; Path = $Host51 }
    [pscustomobject]@{ Name = 'PowerShell 7';           Path = $Host7 }
)

try {
    foreach ($target in $targets) {
        Write-Host ''
        Write-Host ('=' * 70)
        Write-Host "  $($target.Name)"
        Write-Host ('=' * 70)

        if ([string]::IsNullOrWhiteSpace($target.Path) -or -not (Test-Path -LiteralPath $target.Path)) {
            Write-Host "  已跳过：找不到可执行文件" -ForegroundColor Yellow
            continue
        }

        & $target.Path -NoProfile -ExecutionPolicy Bypass -File $bootstrapFile $testFile
        $failed = $LASTEXITCODE

        [pscustomobject]@{
            Host       = $target.Name
            FailedCount = $failed
            Success    = ($failed -eq 0)
        }
    }
} finally {
    Remove-Item -LiteralPath $bootstrapFile -ErrorAction SilentlyContinue
}
