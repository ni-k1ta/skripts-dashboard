<#
.SYNOPSIS
    Создаёт ярлык «Scripts Dashboard» на рабочем столе и в меню «Пуск».

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\Install.ps1
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\Install.ps1 -AutoStart
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\Install.ps1 -Uninstall
#>
[CmdletBinding()]
param(
    [switch]$Uninstall,
    [switch]$NoDesktop,
    [switch]$NoStartMenu,
    [switch]$AutoStart
)

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
Import-Module (Join-Path $root 'src\ScriptsDashboard.Core.psm1') -Force -DisableNameChecking

$name = 'Scripts Dashboard.lnk'
$targets = @()
if (-not $NoDesktop) { $targets += Join-Path ([Environment]::GetFolderPath('Desktop')) $name }
if (-not $NoStartMenu) { $targets += Join-Path ([Environment]::GetFolderPath('Programs')) $name }

if ($Uninstall) {
    foreach ($t in @($targets) + @(Get-DashboardAutoStartPath)) {
        if (Test-Path -LiteralPath $t) { Remove-Item -LiteralPath $t -Force; Write-Host "Удалён ярлык: $t" }
    }
    Write-Host 'Готово. Сами файлы программы и настройки (%APPDATA%\ScriptsDashboard) не тронуты.'
    return
}

# Файлы, скачанные из интернета/скопированные с другой машины, могут быть помечены как «заблокированные»
Get-ChildItem -LiteralPath $root -Recurse -File | Unblock-File -ErrorAction SilentlyContinue

$l = Get-DashboardLauncher -AppRoot $root
foreach ($t in $targets) {
    New-WindowsShortcut -Path $t -TargetPath $l.TargetPath -Arguments $l.Arguments -WorkingDirectory $root `
        -IconLocation $l.IconLocation -Description 'Панель запуска скриптов'
    Write-Host "Создан ярлык: $t"
}
if ($AutoStart) {
    Set-DashboardAutoStart -Enabled $true -AppRoot $root
    Write-Host "Добавлено в автозагрузку: $(Get-DashboardAutoStartPath)"
}
Write-Host ''
Write-Host 'Готово. Запустите «Scripts Dashboard» с рабочего стола или из меню «Пуск».' -ForegroundColor Green
