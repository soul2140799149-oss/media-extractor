[CmdletBinding()]
param(
    [string]$TaskName = "MediaExtractorService",
    [switch]$SkipStart
)

$ErrorActionPreference = "Stop"

$projectRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot ".."))
$pythonwPath = Join-Path $projectRoot ".venv\Scripts\pythonw.exe"
$runnerPath = Join-Path $projectRoot "scripts\run_service_task.pyw"
$launcherPath = Join-Path $projectRoot "scripts\start_service.pyw"
$envExamplePath = Join-Path $projectRoot ".env.example"
$envPath = Join-Path $projectRoot ".env"

foreach ($requiredFile in @($pythonwPath, $runnerPath, $launcherPath, $envExamplePath)) {
    if (-not (Test-Path -LiteralPath $requiredFile -PathType Leaf)) {
        throw "缺少必需文件：$requiredFile。请先按 README 创建 .venv 并安装依赖。"
    }
}

if (-not (Test-Path -LiteralPath $envPath -PathType Leaf)) {
    $content = [IO.File]::ReadAllText($envExamplePath, [Text.Encoding]::UTF8)
    $bytes = New-Object byte[] 32
    $random = [Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        $random.GetBytes($bytes)
    }
    finally {
        $random.Dispose()
    }
    $secret = -join ($bytes | ForEach-Object { $_.ToString("x2") })
    if ($content -match '(?m)^SECRET_KEY=') {
        $content = [regex]::Replace($content, '(?m)^SECRET_KEY=.*$', "SECRET_KEY=$secret")
    }
    else {
        $content += "`r`nSECRET_KEY=$secret`r`n"
    }
    $utf8NoBom = New-Object Text.UTF8Encoding($false)
    [IO.File]::WriteAllText($envPath, $content, $utf8NoBom)
    Write-Host "已从 .env.example 创建本机 .env，并生成随机 SECRET_KEY。"
}

$currentUser = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$action = New-ScheduledTaskAction `
    -Execute $pythonwPath `
    -Argument ('"{0}"' -f $runnerPath) `
    -WorkingDirectory $projectRoot
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $currentUser
$settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -StartWhenAvailable `
    -RestartCount 3 `
    -RestartInterval (New-TimeSpan -Minutes 1) `
    -ExecutionTimeLimit ([TimeSpan]::Zero) `
    -MultipleInstances IgnoreNew
$principal = New-ScheduledTaskPrincipal `
    -UserId $currentUser `
    -LogonType Interactive `
    -RunLevel Highest
$task = New-ScheduledTask `
    -Action $action `
    -Trigger $trigger `
    -Settings $settings `
    -Principal $principal `
    -Description "Media Extractor Flask backend for phone and PWA access"

Register-ScheduledTask -TaskName $TaskName -InputObject $task -Force | Out-Null

$desktop = [Environment]::GetFolderPath("Desktop")
$shortcutPath = Join-Path $desktop "启动媒体提取服务.lnk"
$shell = New-Object -ComObject WScript.Shell
$shortcut = $shell.CreateShortcut($shortcutPath)
$shortcut.TargetPath = $pythonwPath
$shortcut.Arguments = '"{0}"' -f $launcherPath
$shortcut.WorkingDirectory = $projectRoot
$shortcut.Description = "启动媒体提取后台服务并打开本机页面"
$shortcut.Save()

Write-Host "已注册计划任务：$TaskName"
Write-Host "已创建桌面快捷方式：$shortcutPath"
Write-Host "关闭浏览器或终端不会停止计划任务；注销或重启后会在登录时自动启动。"

if (-not $SkipStart) {
    Start-Process -FilePath $pythonwPath -ArgumentList ('"{0}"' -f $launcherPath)
    Write-Host "已请求启动服务；浏览器会在健康检查通过后打开。"
}
