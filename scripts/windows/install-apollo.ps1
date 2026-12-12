<#
.SYNOPSIS
    在 Windows 上自动安装并配置 Apollo（含 SudoVDA 虚拟屏与隐私屏）。
.EXAMPLE
    .\install-apollo.ps1 -WebUser "admin" -WebPassword "YourStrongPassword"
#>
param(
    [string]$Version = "0.4.6",
    [string]$WebUser = "admin",
    [Parameter(Mandatory = $true)]
    [string]$WebPassword
)

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = "Stop"

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    throw "请以管理员身份运行此脚本。"
}

$installerUrl = "https://github.com/ClassicOldSong/Apollo/releases/download/v$Version/Apollo-$Version.exe"
$installerPath = Join-Path $env:TEMP "Apollo-$Version.exe"

Write-Host "[1/4] 下载 Apollo v$Version..."
curl.exe -L --retry 3 --fail -o $installerPath $installerUrl

Write-Host "[2/4] 静默安装 Apollo 与 SudoVDA 虚拟显示器驱动..."
$proc = Start-Process -FilePath $installerPath -ArgumentList "/S" -Wait -PassThru
if ($proc.ExitCode -ne 0) {
    throw "Apollo 安装失败，退出码: $($proc.ExitCode)"
}
Remove-Item $installerPath -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 4

$apolloDir = "C:\Program Files\Apollo"
$exePath = Join-Path $apolloDir "sunshine.exe"
$confPath = Join-Path $apolloDir "config\sunshine.conf"

Write-Host "[3/4] 写入管理台凭据与隐私屏配置..."
Stop-Service -Name "ApolloService" -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 2

Push-Location $apolloDir
& $exePath $confPath --creds $WebUser $WebPassword
if ($LASTEXITCODE -ne 0) { throw "设置 Web UI 凭据失败" }
Pop-Location

$existing = @()
if (Test-Path $confPath) {
    $existing = Get-Content $confPath -Encoding UTF8 | Where-Object {
        $_ -and
        $_ -notmatch '^\s*(origin_web_ui_allowed|headless_mode|dd_configuration_option|dd_config_revert_on_disconnect)\s*='
    }
}
$privacyLines = @(
    "origin_web_ui_allowed = lan",
    "headless_mode = enabled",
    "dd_configuration_option = ensure_only_display",
    "dd_config_revert_on_disconnect = enabled"
)
[System.IO.File]::WriteAllLines($confPath, (@($existing) + $privacyLines), [System.Text.UTF8Encoding]::new($false))

Write-Host "[4/4] 启动 ApolloService 并验证状态..."
Start-Service -Name "ApolloService"
Start-Sleep -Seconds 4
Get-Service -Name "ApolloService" | Select-Object Name, Status, StartType | Format-Table -AutoSize
Write-Host "完成！Web 管理台地址: https://127.0.0.1:47990"
