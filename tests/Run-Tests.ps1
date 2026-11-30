<#
.SYNOPSIS
    Тесты Scripts Dashboard без внешних зависимостей (Pester не нужен).

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Run-Tests.ps1
.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Run-Tests.ps1 -SkipGui
#>
param([switch]$SkipGui)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $root 'src\ScriptsDashboard.Core.psm1') -Force -DisableNameChecking

$script:Passed = 0
$script:Failed = New-Object System.Collections.Generic.List[string]
$work = Join-Path ([IO.Path]::GetTempPath()) ('sd-tests-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $work | Out-Null

function Test-Case([string]$Name, [scriptblock]$Body) {
    try { & $Body; $script:Passed++; Write-Host "  [ OK ] $Name" -ForegroundColor Green }
    catch { $script:Failed.Add("$Name — $($_.Exception.Message)"); Write-Host "  [FAIL] $Name — $($_.Exception.Message)" -ForegroundColor Red }
}
function Assert-Equal($Expected, $Actual, [string]$Message = '') {
    if ($Expected -is [string] -or $Actual -is [string]) { $same = [string]$Expected -ceq [string]$Actual }
    else { $same = $Expected -eq $Actual }
    if (-not $same) { throw "$Message ожидалось <$Expected>, получено <$Actual>" }
}
function Assert-True($Condition, [string]$Message = 'условие не выполнено') { if (-not $Condition) { throw $Message } }

function New-TestScript([string]$Name = 'test.ps1', [string]$Body = 'exit 0') {
    $p = Join-Path $work $Name
    $d = Split-Path -Parent $p
    if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    [IO.File]::WriteAllText($p, $Body)
    $p
}

Write-Host "`n== Аргументы PowerShell ==" -ForegroundColor Cyan

Test-Case 'Распознаёт ключи до -File' {
    $a = '-NoProfile -ExecutionPolicy Bypass -File "{script}"'
    Assert-True (Test-ArgumentSwitch $a 'NoProfile')
    Assert-True (Test-ArgumentSwitch $a 'Bypass')
    Assert-True (-not (Test-ArgumentSwitch $a 'NoExit'))
}
Test-Case 'Игнорирует ключи после -File (это аргументы скрипта)' {
    Assert-True (-not (Test-ArgumentSwitch '-File "{script}" -NoExit' 'NoExit'))
}
Test-Case 'Понимает сокращения -nop и -ep' {
    Assert-True (Test-ArgumentSwitch '-nop -ep bypass -f x.ps1' 'NoProfile')
    Assert-True (Test-ArgumentSwitch '-nop -ep bypass -f x.ps1' 'Bypass')
}
Test-Case 'Включение -NoExit добавляет его в начало' {
    Assert-Equal '-NoExit -NoProfile -File "{script}" -Name 1' (Set-ArgumentSwitch '-NoProfile -File "{script}" -Name 1' 'NoExit' $true)
}
Test-Case 'Выключение ключа не трогает хвост' {
    Assert-Equal '-NoProfile -File "{script}" -NoExit' (Set-ArgumentSwitch '-NoExit -NoProfile -File "{script}" -NoExit' 'NoExit' $false)
}
Test-Case 'Bypass заменяет другую политику' {
    Assert-Equal '-ExecutionPolicy Bypass -NoProfile -File a.ps1' (Set-ArgumentSwitch '-NoProfile -ExecutionPolicy RemoteSigned -File a.ps1' 'Bypass' $true)
    Assert-Equal '-NoProfile -File a.ps1' (Set-ArgumentSwitch '-NoProfile -ExecutionPolicy Bypass -File a.ps1' 'Bypass' $false)
}
Test-Case 'Работает с пустой строкой и без -File' {
    Assert-Equal '-NoExit' (Set-ArgumentSwitch '' 'NoExit' $true)
    Assert-Equal '' (Set-ArgumentSwitch '-NoExit' 'NoExit' $false)
    Assert-Equal '-NoExit -Command "Get-Date"' (Set-ArgumentSwitch '-Command "Get-Date"' 'NoExit' $true)
}
Test-Case 'Повторное включение не дублирует ключ' {
    $a = Set-ArgumentSwitch '-NoExit -File x.ps1' 'NoExit' $true
    Assert-Equal 1 ([regex]::Matches($a, '-NoExit').Count)
}
Test-Case 'Test-IsPowerShellHost' {
    Assert-True (Test-IsPowerShellHost 'powershell.exe')
    Assert-True (Test-IsPowerShellHost '"C:\Program Files\PowerShell\7\pwsh.exe"')
    Assert-True (-not (Test-IsPowerShellHost 'cmd.exe'))
    Assert-True (-not (Test-IsPowerShellHost '{script}'))
    Assert-True (-not (Test-IsPowerShellHost ''))
}

Write-Host "`n== Подстановки и строка запуска ==" -ForegroundColor Cyan

Test-Case 'Подстановка {script} {dir} {name} {file}' {
    $p = New-TestScript 'sub dir\Мой скрипт.ps1'
    $e = New-ScriptEntry -Path $p
    $dir = Split-Path -Parent $p
    Assert-Equal "`"$p`" | $dir | Мой скрипт | Мой скрипт.ps1" (Expand-EntryTemplate '"{script}" | {DIR} | {name} | {file}' $e)
}
Test-Case 'Символ $ в пути не ломает подстановку' {
    $p = New-TestScript 'price$1.ps1'
    $e = New-ScriptEntry -Path $p
    Assert-Equal "-File `"$p`"" (Expand-EntryTemplate '-File "{script}"' $e)
}
Test-Case 'Раскрываются переменные среды' {
    $e = New-ScriptEntry -Path (New-TestScript)
    Assert-Equal "$env:USERPROFILE\x" (Expand-EntryTemplate '%USERPROFILE%\x' $e)
}
Test-Case 'Строка запуска по умолчанию для .ps1' {
    $p = New-TestScript 'a b.ps1'
    $i = Get-EntryLaunchInfo -Entry (New-ScriptEntry -Path $p)
    Assert-Equal 'powershell.exe' $i.FileName
    Assert-Equal "-NoProfile -ExecutionPolicy Bypass -File `"$p`"" $i.Arguments
    Assert-Equal (Split-Path -Parent $p) $i.WorkingDirectory
    Assert-Equal '' $i.Verb
    Assert-Equal 'Normal' ([string]$i.WindowStyle)
}
Test-Case 'Администратор -> verb runas' {
    $e = New-ScriptEntry -Path (New-TestScript)
    $e.RunAsAdmin = $true
    Assert-Equal 'runas' (Get-EntryLaunchInfo -Entry $e).Verb
    $e.RunAsAdmin = $false
    Assert-Equal 'runas' (Get-EntryLaunchInfo -Entry $e -AsAdmin).Verb
}
Test-Case 'pwsh от администратора получает -WorkingDirectory (Windows его теряет при повышении)' {
    $p = New-TestScript
    $e = New-ScriptEntry -Path $p
    $e.Executable = 'pwsh.exe'; $e.RunAsAdmin = $true
    Assert-True ((Get-EntryLaunchInfo -Entry $e).Arguments.StartsWith("-WorkingDirectory `"$(Split-Path -Parent $p)`" -NoProfile"))
    $e.WorkingDirectory = 'C:\'
    Assert-True ((Get-EntryLaunchInfo -Entry $e).Arguments.StartsWith('-WorkingDirectory "C:\\" '))
    $e.Arguments = '-wd D:\x -File "{script}"'
    Assert-Equal 1 ([regex]::Matches((Get-EntryLaunchInfo -Entry $e).Arguments, '(?i)-w').Count)
    $e.RunAsAdmin = $false
    Assert-True (-not (Get-EntryLaunchInfo -Entry $e -ExtraArguments '').Arguments.Contains('-WorkingDirectory'))
    $e.Executable = 'powershell.exe'; $e.RunAsAdmin = $true; $e.Arguments = '-File "{script}"'
    Assert-True (-not (Get-EntryLaunchInfo -Entry $e).Arguments.Contains('-WorkingDirectory')) '5.1 не знает -WorkingDirectory'
}
Test-Case 'Скрытое окно добавляет -WindowStyle Hidden для PowerShell' {
    $e = New-ScriptEntry -Path (New-TestScript)
    $e.WindowStyle = 'Hidden'
    $i = Get-EntryLaunchInfo -Entry $e
    Assert-True ($i.Arguments.StartsWith('-WindowStyle Hidden ')) $i.Arguments
    Assert-Equal 'Hidden' ([string]$i.WindowStyle)
    $e.Arguments = '-w hidden -File "{script}"'
    Assert-Equal 1 ([regex]::Matches((Get-EntryLaunchInfo -Entry $e).Arguments, '(?i)-w').Count)
}
Test-Case 'Доп. аргументы дописываются в конец' {
    $e = New-ScriptEntry -Path (New-TestScript)
    Assert-True ((Get-EntryLaunchInfo -Entry $e -ExtraArguments ' -Verbose ').Arguments.EndsWith('" -Verbose'))
}
Test-Case 'Несуществующая рабочая папка -> папка скрипта' {
    $p = New-TestScript
    $e = New-ScriptEntry -Path $p
    $e.WorkingDirectory = 'Z:\no\such\dir'
    Assert-Equal (Split-Path -Parent $p) (Get-EntryLaunchInfo -Entry $e).WorkingDirectory
}
Test-Case 'Не-ps1 файлы открываются напрямую' {
    $p = New-TestScript 'my job.cmd' '@echo off'
    $e = New-ScriptEntry -Path $p
    Assert-Equal '{script}' $e.Executable
    $i = Get-EntryLaunchInfo -Entry $e
    Assert-Equal $p $i.FileName
    Assert-Equal "`"$p`"" (Format-CommandLine $i.FileName '')
    Assert-Equal 'C:\x.exe -a' (Format-CommandLine 'C:\x.exe' '-a')
}
Test-Case 'Реальный запуск скрипта и код выхода' {
    $p = New-TestScript 'exit7.ps1' 'exit 7'
    $e = New-ScriptEntry -Path $p
    $e.WindowStyle = 'Hidden'
    $proc = Start-ScriptEntry -Entry $e
    Assert-True ($null -ne $proc) 'процесс не вернулся'
    Assert-True ($proc.WaitForExit(30000)) 'скрипт не завершился за 30 с'
    Assert-Equal 7 $proc.ExitCode
}
Test-Case 'Рабочая папка реально применяется' {
    $out = Join-Path $work 'cwd.txt'
    $p = New-TestScript 'cwd.ps1' "(Get-Location).Path | Set-Content -LiteralPath '$out'"
    $e = New-ScriptEntry -Path $p
    $e.WindowStyle = 'Hidden'
    $e.WorkingDirectory = '%TEMP%'
    $proc = Start-ScriptEntry -Entry $e
    Assert-True ($proc.WaitForExit(30000))
    Assert-Equal ([IO.Path]::GetFullPath($env:TEMP).TrimEnd('\')) ((Get-Content -LiteralPath $out).Trim().TrimEnd('\'))
}

Write-Host "`n== Модель ==" -ForegroundColor Cyan

Test-Case 'Уведомления об изменениях (INotifyPropertyChanged)' {
    $e = New-Object ScriptsDashboard.ScriptEntry
    $names = New-Object System.Collections.Generic.List[string]
    $e.add_PropertyChanged({ param($s, $a) $names.Add($a.PropertyName) })
    $e.Group = 'Сеть'
    $e.RunningCount = 1
    foreach ($n in 'Group', 'DisplayGroup', 'GroupSortKey', 'RunningCount', 'IsRunning', 'StatusText') {
        Assert-True ($names.Contains($n)) "нет уведомления $n"
    }
}
Test-Case 'Вычисляемые свойства' {
    $e = New-Object ScriptsDashboard.ScriptEntry
    $e.Name = '  бэкап'
    Assert-Equal 'Б' $e.Initial
    Assert-Equal 'Без группы' $e.DisplayGroup
    Assert-True ($e.Color -match '^#[0-9A-F]{6}$')
    $e.WindowStyle = 'hidden'
    Assert-Equal 'Hidden' $e.WindowStyle
    Assert-True $e.IsHidden
    $e.WindowStyle = 'что-то'
    Assert-Equal 'Normal' $e.WindowStyle
}
Test-Case 'Текст статуса' {
    $e = New-ScriptEntry -Path (New-TestScript)
    Assert-Equal 'ещё не запускался' $e.StatusText
    $e.LastRun = (Get-Date).Date.AddHours(9).AddMinutes(5)
    $e.LastExitCode = 0
    Assert-Equal 'запуск сегодня в 09:05 · успешно' $e.StatusText
    $e.LastExitCode = 3
    Assert-True $e.HasError
    Assert-True ($e.StatusText.EndsWith('код 3'))
    $e.LastExitCode = [ScriptsDashboard.ScriptEntry]::ConsoleClosedCode
    Assert-True (-not $e.HasError)
    $e.RunningCount = 2
    Assert-Equal 'выполняется: 2 шт.' $e.StatusText
    $e.RunningCount = 0
    $e.ScriptPath = 'Z:\missing.ps1'
    Assert-Equal 'файл не найден' $e.StatusText
}
Test-Case 'DisplayPath сокращает профиль до ~' {
    $e = New-Object ScriptsDashboard.ScriptEntry
    $e.ScriptPath = '%USERPROFILE%\Scripts\a.ps1'
    Assert-Equal '~\Scripts\a.ps1' $e.DisplayPath
}
Test-Case 'Фильтр поиска' {
    $e = New-Object ScriptsDashboard.ScriptEntry
    $e.Name = 'Очистка Temp'; $e.Group = 'Обслуживание'; $e.ScriptPath = 'C:\s\clean.ps1'
    Assert-True (Test-EntryMatchesFilter $e '')
    Assert-True (Test-EntryMatchesFilter $e 'очист обслуж')
    Assert-True (Test-EntryMatchesFilter $e 'CLEAN')
    Assert-True (-not (Test-EntryMatchesFilter $e 'очистка backup'))
}
Test-Case 'Поиск дубликатов' {
    $p = New-TestScript
    $a = New-ScriptEntry -Path $p
    $b = New-ScriptEntry -Path $p
    Assert-True (Test-DuplicateEntry -Entry $b -Existing @($a))
    Assert-True (-not (Test-DuplicateEntry -Entry $a -Existing @($a)))
    $b.Arguments = '-NoExit ' + $b.Arguments
    Assert-True (-not (Test-DuplicateEntry -Entry $b -Existing @($a)))
}
Test-Case 'Копия записи' {
    $e = New-ScriptEntry -Path (New-TestScript)
    $e.Group = 'G'; $e.RunAsAdmin = $true; $e.LastExitCode = 5
    $c = Copy-ScriptEntry $e
    Assert-True ($c.Id -ne $e.Id)
    Assert-Equal 'G' $c.Group
    Assert-True $c.RunAsAdmin
    Assert-Equal $null $c.LastExitCode
    Assert-Equal $e.Id (Copy-ScriptEntry $e -KeepId).Id
}

Write-Host "`n== Конфиг ==" -ForegroundColor Cyan

Test-Case 'Сохранение и загрузка (кириллица, дата, одна запись)' {
    $cfg = Join-Path $work 'cfg1\config.json'
    $e = New-ScriptEntry -Path (New-TestScript 'бэкап.ps1')
    $e.Group = 'Резервные копии'; $e.Description = 'Ночной "бэкап"'; $e.RunAsAdmin = $true; $e.Order = 4
    $e.WindowStyle = 'Minimized'
    $when = Get-Date -Year 2026 -Month 3 -Day 1 -Hour 10 -Minute 20 -Second 0 -Millisecond 0
    $e.LastRun = $when; $e.LastExitCode = 2
    $s = Get-DashboardDefaultSettings
    $s.Topmost = $true
    Export-DashboardConfig -Path $cfg -Settings $s -Scripts @($e)
    $raw = [IO.File]::ReadAllBytes($cfg)
    Assert-True (-not ($raw[0] -eq 0xEF -and $raw[1] -eq 0xBB)) 'JSON не должен начинаться с BOM'

    $loaded = Import-DashboardConfig -Path $cfg
    Assert-Equal 1 $loaded.Scripts.Count
    $l = $loaded.Scripts[0]
    foreach ($n in 'Id', 'Name', 'Group', 'ScriptPath', 'Executable', 'Arguments', 'WorkingDirectory', 'WindowStyle', 'Description') {
        Assert-Equal $e.$n $l.$n "поле $n"
    }
    Assert-True $l.RunAsAdmin
    Assert-Equal 4 $l.Order
    Assert-Equal $when $l.LastRun
    Assert-Equal 2 $l.LastExitCode
    Assert-True $loaded.Settings.Topmost
}
Test-Case 'Пустой список сохраняется как []' {
    $cfg = Join-Path $work 'cfg2\config.json'
    Export-DashboardConfig -Path $cfg -Settings (Get-DashboardDefaultSettings) -Scripts @()
    Assert-True ((Get-Content -LiteralPath $cfg -Raw) -match '"Scripts":\s*\[\s*\]')
    Assert-Equal 0 (Import-DashboardConfig -Path $cfg).Scripts.Count
}
Test-Case 'Повторное сохранение создаёт .bak' {
    $cfg = Join-Path $work 'cfg3\config.json'
    Export-DashboardConfig -Path $cfg -Settings (Get-DashboardDefaultSettings) -Scripts @()
    Export-DashboardConfig -Path $cfg -Settings (Get-DashboardDefaultSettings) -Scripts @((New-ScriptEntry -Path (New-TestScript)))
    Assert-True (Test-Path "$cfg.bak")
    Assert-True (-not (Test-Path "$cfg.tmp"))
    Assert-Equal 1 (Import-DashboardConfig -Path $cfg).Scripts.Count
}
Test-Case 'Битый JSON не роняет программу и сохраняется отдельно' {
    $cfg = Join-Path $work 'cfg4\config.json'
    New-Item -ItemType Directory -Path (Split-Path $cfg) -Force | Out-Null
    [IO.File]::WriteAllText($cfg, '{ "Scripts": [ oops')
    $l = Import-DashboardConfig -Path $cfg
    Assert-Equal 0 $l.Scripts.Count
    Assert-True ($l.Warning)
    Assert-True (@(Get-ChildItem (Split-Path $cfg) -Filter 'config.json.broken-*').Count -eq 1)
}
Test-Case 'Неизвестные настройки игнорируются, недостающие берутся по умолчанию' {
    $cfg = Join-Path $work 'cfg5\config.json'
    New-Item -ItemType Directory -Path (Split-Path $cfg) -Force | Out-Null
    [IO.File]::WriteAllText($cfg, '{"Settings":{"Topmost":true,"Bogus":1},"Scripts":[{"Name":"X","ScriptPath":"C:\\x.ps1"}]}')
    $l = Import-DashboardConfig -Path $cfg
    Assert-True $l.Settings.Topmost
    Assert-True (-not $l.Settings.PSObject.Properties['Bogus'])
    Assert-Equal '{dir}' $l.Settings.DefaultWorkingDirectory
    Assert-Equal 'X' $l.Scripts[0].Name
    Assert-Equal 'Normal' $l.Scripts[0].WindowStyle
}
Test-Case 'Путь к конфигу: переменная среды и портативный режим' {
    $old = $env:SCRIPTSDASHBOARD_CONFIG
    try {
        $env:SCRIPTSDASHBOARD_CONFIG = 'X:\c.json'
        Assert-Equal 'X:\c.json' (Get-DashboardConfigPath -AppRoot $work)
        $env:SCRIPTSDASHBOARD_CONFIG = $null
        $portable = Join-Path $work 'portable'
        New-Item -ItemType Directory -Path $portable -Force | Out-Null
        Assert-True ((Get-DashboardConfigPath -AppRoot $portable) -like '*\ScriptsDashboard\config.json')
        [IO.File]::WriteAllText((Join-Path $portable 'config.json'), '{}')
        Assert-Equal (Join-Path $portable 'config.json') (Get-DashboardConfigPath -AppRoot $portable)
    } finally { $env:SCRIPTSDASHBOARD_CONFIG = $old }
}
Test-Case 'Перетаскивание папки берёт только .ps1' {
    $d = Join-Path $work 'dropdir'
    New-Item -ItemType Directory -Path $d -Force | Out-Null
    'a.ps1', 'b.ps1', 'c.txt' | ForEach-Object { [IO.File]::WriteAllText((Join-Path $d $_), '') }
    $r = @(Resolve-DroppedPaths @($d, (Join-Path $d 'c.txt'), 'Z:\nope.ps1'))
    Assert-Equal 3 $r.Count
    Assert-True ($r[0] -like '*a.ps1' -and $r[1] -like '*b.ps1' -and $r[2] -like '*c.txt')
}

Write-Host "`n== Ярлыки ==" -ForegroundColor Cyan

Test-Case 'Поиск пути скрипта в аргументах' {
    $cases = @(
        @('-NoProfile -File "C:\My Scripts\a.ps1" -x 1', 'C:\My Scripts\a.ps1'),
        @('-ExecutionPolicy Bypass -f C:\s\b.ps1', 'C:\s\b.ps1'),
        @("-Command `"& 'C:\Dir X\c.ps1' -Force`"", 'C:\Dir X\c.ps1'),
        @('-Command "& C:\s\d.ps1"', 'C:\s\d.ps1'),
        @('"C:\e.ps1"', 'C:\e.ps1'),
        @('-NoExit -Command Get-Date', $null)
    )
    foreach ($c in $cases) {
        $r = Find-ScriptPathInArguments $c[0]
        if ($null -eq $c[1]) { Assert-True ($null -eq $r) "для <$($c[0])> ничего не должно находиться" }
        else {
            Assert-Equal $c[1] $r.Path "для <$($c[0])>"
            Assert-Equal $c[1] $c[0].Substring($r.Index, $r.Length)
        }
    }
}

$shellOk = $true
try { New-WindowsShortcut -Path (Join-Path $work 'probe.lnk') -TargetPath 'cmd.exe' } catch { $shellOk = $false }
if ($shellOk) {
    Test-Case 'Ярлык с эмодзи и иероглифами в имени (не-ANSI символы)' {
        $script = New-TestScript 'юникод ✓\скрипт 日本.ps1'
        $lnk = Join-Path $work 'Задача 🚀 日本.lnk'
        New-WindowsShortcut -Path $lnk -TargetPath 'powershell.exe' -Arguments "-File `"$script`""
        $e = Import-ShortcutFile -Path $lnk
        Assert-Equal 'Задача 🚀 日本' $e.Name
        Assert-Equal $script $e.ScriptPath
        Assert-True $e.FileExists
    }
    Test-Case 'Импорт ярлыка на powershell.exe -File' {
        $script = New-TestScript 'lnk dir\job.ps1'
        $lnk = Join-Path $work 'Моя задача.lnk'
        New-WindowsShortcut -Path $lnk -TargetPath "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe" `
            -Arguments "-NoProfile -ExecutionPolicy Bypass -File `"$script`" -Mode Full" -WorkingDirectory (Split-Path $script) -Description 'Описание'
        $e = Import-ShortcutFile -Path $lnk
        Assert-Equal 'Моя задача' $e.Name
        Assert-Equal 'powershell.exe' $e.Executable
        Assert-Equal $script $e.ScriptPath
        Assert-Equal '-NoProfile -ExecutionPolicy Bypass -File "{script}" -Mode Full' $e.Arguments
        Assert-Equal '{dir}' $e.WorkingDirectory
        Assert-Equal 'Описание' $e.Description
        Assert-True (-not $e.RunAsAdmin)
        # итоговая команда совпадает с исходной
        Assert-Equal "-NoProfile -ExecutionPolicy Bypass -File `"$script`" -Mode Full" (Get-EntryLaunchInfo -Entry $e).Arguments
    }
    Test-Case 'Импорт ярлыка с флагом «от имени администратора» и -WindowStyle Hidden' {
        $script = New-TestScript 'admin.ps1'
        $lnk = Join-Path $work 'admin.lnk'
        New-WindowsShortcut -Path $lnk -TargetPath 'powershell.exe' -Arguments "-WindowStyle Hidden -File $script" -WorkingDirectory 'C:\'
        $bytes = [IO.File]::ReadAllBytes($lnk)
        $bytes[0x15] = $bytes[0x15] -bor 0x20     # LinkFlags |= RunAsUser (0x2000)
        [IO.File]::WriteAllBytes($lnk, $bytes)
        $e = Import-ShortcutFile -Path $lnk
        Assert-True $e.RunAsAdmin
        Assert-Equal 'Hidden' $e.WindowStyle
        Assert-Equal 'C:\' $e.WorkingDirectory
        Assert-Equal '-WindowStyle Hidden -File {script}' $e.Arguments
    }
    Test-Case 'Импорт ярлыка на .bat' {
        $bat = New-TestScript 'run.bat' '@echo hi'
        $lnk = Join-Path $work 'bat.lnk'
        New-WindowsShortcut -Path $lnk -TargetPath $bat -Arguments '/q'
        $e = Import-ShortcutFile -Path $lnk
        Assert-Equal '{script}' $e.Executable
        Assert-Equal $bat $e.ScriptPath
        Assert-Equal '/q' $e.Arguments
    }
} else {
    Write-Host '  [SKIP] WScript.Shell недоступен — тесты ярлыков пропущены' -ForegroundColor Yellow
}

Write-Host "`n== Файлы проекта ==" -ForegroundColor Cyan

function Get-PsFiles { Get-ChildItem -LiteralPath $root -Recurse -File | Where-Object { $_.Extension -in '.ps1', '.psm1' } }
Test-Case '.ps1/.psm1 сохранены в UTF-8 с BOM (иначе PowerShell 5.1 ломает кириллицу)' {
    foreach ($f in Get-PsFiles) {
        $b = [IO.File]::ReadAllBytes($f.FullName)
        Assert-True ($b.Length -ge 3 -and $b[0] -eq 0xEF -and $b[1] -eq 0xBB -and $b[2] -eq 0xBF) "нет BOM: $($f.Name)"
    }
}
Test-Case 'Скрипты без синтаксических ошибок' {
    foreach ($f in Get-PsFiles) {
        $tokens = $null; $errors = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$errors)
        Assert-True ($errors.Count -eq 0) "$($f.Name): $($errors | Select-Object -First 1)"
    }
}
Test-Case 'Иконка читается' {
    Add-Type -AssemblyName System.Drawing
    $ico = New-Object System.Drawing.Icon((Join-Path $root 'assets\app.ico'), 16, 16)
    Assert-Equal 16 $ico.Width
}

if (-not $SkipGui) {
    Write-Host "`n== Интерфейс ==" -ForegroundColor Cyan

    Test-Case 'XAML загружается, все именованные элементы на месте' {
        Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml
        $app = [System.Windows.Application]::Current
        if (-not $app) { $app = New-Object System.Windows.Application }
        $app.Resources.MergedDictionaries.Add([System.Windows.Markup.XamlReader]::Parse([IO.File]::ReadAllText((Join-Path $root 'src\Theme.xaml'))))
        $main = [System.Windows.Markup.XamlReader]::Parse([IO.File]::ReadAllText((Join-Path $root 'src\MainWindow.xaml')))
        $edit = [System.Windows.Markup.XamlReader]::Parse([IO.File]::ReadAllText((Join-Path $root 'src\EditWindow.xaml')))
        # имена, которые использует код, берём прямо из ScriptsDashboard.ps1
        $code = [IO.File]::ReadAllText((Join-Path $root 'ScriptsDashboard.ps1'))
        $blocks = [regex]::Matches($code, "Get-ControlMap \`$(?<w>\S+) @\((?<names>[^)]*)\)")
        Assert-Equal 2 $blocks.Count 'блоков Get-ControlMap'
        foreach ($b in $blocks) {
            $win = if ($b.Groups['w'].Value -eq 'dlg') { $edit } else { $main }
            foreach ($m in [regex]::Matches($b.Groups['names'].Value, "'(\w+)'")) {
                Assert-True ($null -ne $win.FindName($m.Groups[1].Value)) "нет элемента $($m.Groups[1].Value)"
            }
        }
    }

    Test-Case 'Smoke: панель запускается, открывает окна и закрывается' {
        $cfg = Join-Path $work 'smoke\config.json'
        $s1 = New-ScriptEntry -Path (New-TestScript 'smoke1.ps1')
        $s2 = New-ScriptEntry -Path 'Z:\missing.ps1'
        $s2.Group = 'Группа'; $s2.RunAsAdmin = $true; $s2.WindowStyle = 'Hidden'; $s2.Description = 'тест'
        Export-DashboardConfig -Path $cfg -Settings (Get-DashboardDefaultSettings) -Scripts @($s1, $s2)
        $env:SCRIPTSDASHBOARD_CONFIG = $cfg
        try {
            $psi = New-Object System.Diagnostics.ProcessStartInfo
            $psi.FileName = (Get-Process -Id $PID).Path
            $psi.Arguments = '-NoProfile -ExecutionPolicy Bypass -STA -File "{0}" -SmokeTest' -f (Join-Path $root 'ScriptsDashboard.ps1')
            $psi.UseShellExecute = $false
            $psi.RedirectStandardError = $true
            $psi.RedirectStandardOutput = $true
            $p = [System.Diagnostics.Process]::Start($psi)
            $errTask = $p.StandardError.ReadToEndAsync()
            $outTask = $p.StandardOutput.ReadToEndAsync()
            if (-not $p.WaitForExit(60000)) { $p.Kill(); throw 'панель не закрылась за 60 с' }
            $err = $errTask.Result.Trim()
            Assert-True ($p.ExitCode -eq 0) "код $($p.ExitCode): $err $($outTask.Result.Trim())"
            Assert-Equal 2 (Import-DashboardConfig -Path $cfg).Scripts.Count 'конфиг после выхода'
        } finally { $env:SCRIPTSDASHBOARD_CONFIG = $null }
    }
}

Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue

Write-Host ''
if ($script:Failed.Count -eq 0) {
    Write-Host "Все тесты пройдены: $($script:Passed)" -ForegroundColor Green
    exit 0
}
Write-Host "Пройдено: $($script:Passed), провалено: $($script:Failed.Count)" -ForegroundColor Red
$script:Failed | ForEach-Object { Write-Host "  - $_" -ForegroundColor Red }
exit 1
