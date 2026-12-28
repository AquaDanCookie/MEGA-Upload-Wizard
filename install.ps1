# Installs MEGA Upload Wizard for the current user. No administrator rights needed.
#   install.cmd             install or update
#   install.cmd -Uninstall  remove it again
param([switch]$Uninstall)

Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'

$app = Join-Path $env:LOCALAPPDATA 'Programs\MEGA Upload Wizard'
$programs = [Environment]::GetFolderPath('Programs')
$linkName = 'MEGA Upload Wizard.lnk'
$link = Join-Path $programs $linkName
$files = @('mega-upload-wizard.ps1', 'mega-upload-wizard.cmd', 'mega-upload-wizard.ico')

function Wait-ForReader {
    if (-not [Console]::IsInputRedirected) {
        Write-Host 'Press Enter to close...' -NoNewline
        [void]$Host.UI.ReadLine()
    }
}

try {
    if ($Uninstall) {
        foreach ($path in @($files | ForEach-Object { Join-Path $app $_ }) + $link) {
            if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
        }
        if ((Test-Path -LiteralPath $app) -and @(Get-ChildItem -LiteralPath $app -Force).Count -eq 0) {
            Remove-Item -LiteralPath $app
        }
        Write-Host 'MEGA Upload Wizard was removed.'
        Wait-ForReader
        exit 0
    }

    [void][IO.Directory]::CreateDirectory($app)
    foreach ($name in $files) {
        $from = Join-Path $PSScriptRoot $name
        if ($name -like '*.ico') { $from = Join-Path (Join-Path $PSScriptRoot 'assets') $name }
        $to = Join-Path $app $name
        Copy-Item -LiteralPath $from -Destination $to -Force
        Unblock-File -LiteralPath $to
    }

    # WScript.Shell cannot store every Unicode path, so the shortcut is filled in through the Windows shell.
    [IO.File]::WriteAllBytes($link, (New-Object byte[] 0))
    $shortcut = (New-Object -ComObject Shell.Application).Namespace($programs).ParseName($linkName).GetLink
    $shortcut.Path = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $shortcut.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "' + (Join-Path $app $files[0]) + '"'
    $shortcut.WorkingDirectory = $env:USERPROFILE
    $shortcut.Description = 'Upload a file or folder to MEGA and get a share link'
    $shortcut.SetIconLocation((Join-Path $app 'mega-upload-wizard.ico'), 0)
    $shortcut.Save()

    Write-Host "Installed MEGA Upload Wizard in $app and added it to the Start menu."
    if (-not (Get-Command 'rclone.exe' -CommandType Application -ErrorAction SilentlyContinue)) {
        Write-Host 'rclone was not found. Install it with: winget install Rclone.Rclone'
    }
    Wait-ForReader
    exit 0
} catch {
    Write-Host "Error: $($_.Exception.Message)" -ForegroundColor Red
    Wait-ForReader
    exit 1
}
