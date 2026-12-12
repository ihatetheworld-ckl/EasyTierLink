<#
.SYNOPSIS
    在 Windows 上自动安装 EasyTier、放行防火墙，并注册开机自启与异常重启计划任务。
.EXAMPLE
    .\install-easytier.ps1 -NetworkName "my-game-net" -NetworkSecret "ChangeMeStrongSecret"
#>
param(
    [string]$Version = "2.6.4",
    [string]$InstallDir = "C:\Tools\EasyTier",
    [string]$VirtualIP = "10.144.144.1",
    [string]$Hostname = "win-pc",
    [Parameter(Mandatory = $true)]
    [string]$NetworkName,
    [Parameter(Mandatory = $true)]
    [string]$NetworkSecret,
    [string[]]$Peers = @("tcp://et1.fuis.top:11010", "tcp://easytier.weiai.org.cn:11010")
)

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = "Stop"

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    throw "请以管理员身份运行此脚本。"
}

New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
$zipPath = Join-Path $env:TEMP "easytier-windows-x86_64-v$Version.zip"
$url = "https://github.com/EasyTier/EasyTier/releases/download/v$Version/easytier-windows-x86_64-v$Version.zip"

Write-Host "[1/4] 下载 EasyTier v$Version..."
curl.exe -L --retry 3 --fail -o $zipPath $url
Expand-Archive -Path $zipPath -DestinationPath $InstallDir -Force
Remove-Item $zipPath -Force -ErrorAction SilentlyContinue

$coreExe = Get-ChildItem -Path $InstallDir -Recurse -Filter "easytier-core.exe" | Select-Object -First 1 -ExpandProperty FullName
$cliExe = Get-ChildItem -Path $InstallDir -Recurse -Filter "easytier-cli.exe" | Select-Object -First 1 -ExpandProperty FullName
if (-not $coreExe) { throw "未找到 easytier-core.exe" }

Write-Host "[2/4] 配置 Windows 防火墙入站放行..."
foreach ($proto in @("TCP", "UDP")) {
    $ruleName = "EasyTier-$proto-In"
    if (-not (Get-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue)) {
        New-NetFirewallRule -DisplayName $ruleName -Direction Inbound -Action Allow -Enabled True -Profile Any -Protocol $proto -Program $coreExe | Out-Null
    }
}

Write-Host "[3/4] 生成无代理启动脚本 run-easytier.ps1..."
$peerArgs = ($Peers | ForEach-Object { "  -p `"$_`" ``" }) -join "`n"
$ps1Content = @"
`$env:HTTP_PROXY = ""
`$env:HTTPS_PROXY = ""
`$env:ALL_PROXY = ""
`$env:http_proxy = ""
`$env:https_proxy = ""
`$env:all_proxy = ""
& "$coreExe" ``
  --ipv4 $VirtualIP ``
  --hostname $Hostname ``
  --network-name "$NetworkName" ``
  --network-secret "$NetworkSecret" ``
$peerArgs
  --latency-first true ``
  --multi-thread true ``
  --file-log-dir "$InstallDir" ``
  --file-log-level info
"@
$ps1Path = Join-Path $InstallDir "run-easytier.ps1"
[System.IO.File]::WriteAllText($ps1Path, $ps1Content, [System.Text.UTF8Encoding]::new($false))

Write-Host "[4/4] 注册开机自启与异常重启计划任务 EasyTierAutoStart..."
Get-Process -Name "easytier-core" -ErrorAction SilentlyContinue | Stop-Process -Force
Start-Sleep -Seconds 1

$action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$ps1Path`""
$trigger = New-ScheduledTaskTrigger -AtStartup
$trigger.Delay = "PT15S"
$principal = New-ScheduledTaskPrincipal -UserId "SYSTEM" -LogonType ServiceAccount -RunLevel Highest
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) -MultipleInstances IgnoreNew

Register-ScheduledTask -TaskName "EasyTierAutoStart" -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
Start-ScheduledTask -TaskName "EasyTierAutoStart"
Start-Sleep -Seconds 4

& $cliExe peer
