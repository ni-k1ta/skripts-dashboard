<#
.SYNOPSIS
    Scripts Dashboard — одна панель вместо десятка ярлыков на рабочем столе.

.DESCRIPTION
    Окно со списком скриптов: добавить (кнопкой, перетаскиванием, импортом ярлыков),
    настроить строку запуска, запустить. Живёт в трее.
    Обычно запускается через Start-Dashboard.vbs (без мелькания консоли).

.PARAMETER Minimized
    Стартовать свернутым в трей (используется автозагрузкой).

.PARAMETER SmokeTest
    Служебный режим для проверки: открыть все окна, закрыть их и выйти с кодом 0/1.

.PARAMETER ScreenshotDir
    Вместе с -SmokeTest: сохранить снимки окон (PNG) в эту папку.
#>
[CmdletBinding()]
param(
    [switch]$Minimized,
    [switch]$SmokeTest,
    [string]$ScreenshotDir
)

$ErrorActionPreference = 'Stop'
$AppRoot = $PSScriptRoot

# WPF требует STA. Windows PowerShell 5.1 по умолчанию STA, но на всякий случай перезапускаемся.
if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne [System.Threading.ApartmentState]::STA) {
    $exe = (Get-Process -Id $PID).Path
    $extra = @()
    if ($Minimized) { $extra += '-Minimized' }
    if ($SmokeTest) {
        & $exe -NoProfile -ExecutionPolicy Bypass -STA -File $PSCommandPath -SmokeTest -ScreenshotDir "$ScreenshotDir"
        exit $LASTEXITCODE
    }
    $argLine = '-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "{0}" {1}' -f $PSCommandPath, ($extra -join ' ')
    Start-Process -FilePath $exe -ArgumentList $argLine -WindowStyle Hidden
    exit
}

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml, System.Windows.Forms, System.Drawing
Import-Module (Join-Path $AppRoot 'src\ScriptsDashboard.Core.psm1') -Force -DisableNameChecking

$script:SmokeTest = [bool]$SmokeTest
$script:SmokeErrors = New-Object System.Collections.Generic.List[string]

#region Один экземпляр

$script:Mutex = $null
$script:ShowEvent = $null
if (-not $script:SmokeTest) {
    $createdNew = $false
    $script:Mutex = New-Object System.Threading.Mutex($true, 'Local\ScriptsDashboard.Instance', [ref]$createdNew)
    if (-not $createdNew) {
        # Панель уже запущена — просто просим её показаться
        try {
            $ev = [System.Threading.EventWaitHandle]::OpenExisting('Local\ScriptsDashboard.Show')
            [void]$ev.Set()
        } catch { }
        exit
    }
    $script:ShowEvent = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::AutoReset, 'Local\ScriptsDashboard.Show')
}

#endregion

#region Состояние

$script:ConfigPath = Get-DashboardConfigPath -AppRoot $AppRoot
$script:Config = Import-DashboardConfig -Path $script:ConfigPath
$script:Settings = $script:Config.Settings
$script:Items = New-Object 'System.Collections.ObjectModel.ObservableCollection[ScriptsDashboard.ScriptEntry]'
foreach ($e in $script:Config.Scripts) { $script:Items.Add($e) }

$script:FilterText = ''
$script:Running = New-Object System.Collections.ArrayList   # { Entry; Process }
$script:MenuEntry = $null
$script:ExitRequested = $false
$script:Exited = $false
$script:TrayHintShown = $false

#endregion

#region Общие помощники

function Read-XamlFile {
    param([string]$Name)
    $text = [IO.File]::ReadAllText((Join-Path $AppRoot "src\$Name"))
    [System.Windows.Markup.XamlReader]::Parse($text)
}

function Get-ControlMap {
    param($Root, [string[]]$Names)
    $map = @{}
    foreach ($n in $Names) {
        $c = $Root.FindName($n)
        if ($null -eq $c) { throw "В разметке не найден элемент '$n'" }
        $map[$n] = $c
    }
    $map
}

function Show-Error {
    param([string]$Context, $ErrorRecord)
    $msg = if ($ErrorRecord -is [System.Management.Automation.ErrorRecord]) { $ErrorRecord.Exception.Message } else { [string]$ErrorRecord }
    $where = ''
    if ($ErrorRecord -is [System.Management.Automation.ErrorRecord] -and $ErrorRecord.InvocationInfo -and $ErrorRecord.InvocationInfo.PositionMessage) {
        $where = ' [' + $ErrorRecord.InvocationInfo.PositionMessage.Split("`n")[0].Trim() + ']'
    }
    Write-DashboardLog ("ОШИБКА {0}: {1}{2}" -f $Context, $msg, $where)
    if ($script:SmokeTest) { $script:SmokeErrors.Add("$Context`: $msg$where"); return }
    $text = if ($Context) { "$Context`n`n$msg" } else { $msg }
    [void][System.Windows.MessageBox]::Show($text, 'Scripts Dashboard', 'OK', 'Error')
}

function Invoke-Safe {
    <# Обёртка для обработчиков событий: ошибка показывается, а не теряется в скрытой консоли. #>
    param([scriptblock]$Action, [string]$Context = 'Что-то пошло не так')
    try { & $Action } catch { Show-Error $Context $_ }
}

function Confirm-Action {
    param([string]$Text, [string]$Icon = 'Question')
    if ($script:SmokeTest) { return $false }
    $owner = $script:Window
    $r = if ($owner -and $owner.IsVisible) {
        [System.Windows.MessageBox]::Show($owner, $Text, 'Scripts Dashboard', 'YesNo', $Icon)
    } else {
        [System.Windows.MessageBox]::Show($Text, 'Scripts Dashboard', 'YesNo', $Icon)
    }
    $r -eq [System.Windows.MessageBoxResult]::Yes
}

function Enable-DarkTitleBar {
    param([System.Windows.Window]$Window)
    $Window.add_SourceInitialized({
        param($s, $e)
        $h = (New-Object System.Windows.Interop.WindowInteropHelper($s)).Handle
        [ScriptsDashboard.Native]::UseDarkTitleBar($h)
    })
}

function Find-Ancestor {
    param($Element, [type]$Type)
    $el = $Element
    while ($null -ne $el) {
        if ($Type.IsInstanceOfType($el)) { return $el }
        if ($el -is [System.Windows.Media.Visual] -or $el -is [System.Windows.Media.Media3D.Visual3D]) {
            $el = [System.Windows.Media.VisualTreeHelper]::GetParent($el)
        } elseif ($el -is [System.Windows.FrameworkContentElement]) {
            $el = $el.Parent
        } else { return $null }
    }
    $null
}

function New-MenuItem {
    param([string]$Header, [string]$Glyph, [scriptblock]$OnClick, [string]$Gesture)
    $mi = New-Object System.Windows.Controls.MenuItem
    $mi.Header = $Header
    if ($Glyph) {
        $icon = New-Object System.Windows.Controls.TextBlock
        $icon.Text = $Glyph
        $icon.FontFamily = $script:App.FindResource('IconFont')
        $icon.FontSize = 13
        $mi.Icon = $icon
    }
    if ($Gesture) { $mi.InputGestureText = $Gesture }
    if ($OnClick) { $mi.add_Click($OnClick) }
    $mi
}

function Get-Glyph([int]$Code) { [string][char]$Code }

function Save-WindowImage {
    <# Только для -SmokeTest -ScreenshotDir: снимок содержимого окна в PNG. #>
    param([System.Windows.Window]$Window, [string]$Name)
    if (-not $script:SmokeTest -or -not $ScreenshotDir) { return }
    $Window.UpdateLayout()
    $v = [System.Windows.Media.VisualTreeHelper]::GetChild($Window, 0)   # корень шаблона окна = клиентская область
    $bmp = New-Object System.Windows.Media.Imaging.RenderTargetBitmap([int]$v.ActualWidth, [int]$v.ActualHeight, 96, 96, [System.Windows.Media.PixelFormats]::Pbgra32)
    $bmp.Render($v)
    $enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
    $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($bmp))
    if (-not (Test-Path -LiteralPath $ScreenshotDir)) { New-Item -ItemType Directory -Path $ScreenshotDir -Force | Out-Null }
    $fs = [IO.File]::Create((Join-Path $ScreenshotDir "$Name.png"))
    try { $enc.Save($fs) } finally { $fs.Dispose() }
}

function Set-Status {
    param([string]$Text)
    $script:UI.StatusText.Text = '{0:HH:mm}   {1}' -f (Get-Date), $Text
}

function Save-State {
    try {
        Export-DashboardConfig -Path $script:ConfigPath -Settings $script:Settings -Scripts @($script:Items)
    } catch {
        Write-DashboardLog "Не удалось сохранить настройки: $($_.Exception.Message)"
        Set-Status "Не удалось сохранить настройки: $($_.Exception.Message)"
    }
}

#endregion

#region Приложение и тема

$script:App = [System.Windows.Application]::Current
if ($null -eq $script:App) { $script:App = New-Object System.Windows.Application }
$script:App.ShutdownMode = [System.Windows.ShutdownMode]::OnExplicitShutdown
$script:App.Resources.MergedDictionaries.Add((Read-XamlFile 'Theme.xaml'))

$script:IconPath = Join-Path $AppRoot 'assets\app.ico'
$script:WindowIcon = $null
try { $script:WindowIcon = [System.Windows.Media.Imaging.BitmapFrame]::Create([uri]$script:IconPath) } catch { }

#endregion

#region Главное окно

$script:Window = Read-XamlFile 'MainWindow.xaml'
$script:UI = Get-ControlMap $script:Window @(
    'HeaderCount', 'AddButton', 'ImportButton', 'PinButton', 'MenuButton',
    'SearchBox', 'SearchHint', 'ClearSearchButton', 'ScriptList',
    'EmptyState', 'EmptyIcon', 'EmptyText', 'StatusText')
$ui = $script:UI
if ($script:WindowIcon) { $script:Window.Icon = $script:WindowIcon }
Enable-DarkTitleBar $script:Window

# Представление списка: сортировка, группы, фильтр
$script:View = [System.Windows.Data.CollectionViewSource]::GetDefaultView($script:Items)
foreach ($prop in 'GroupSortKey', 'Order', 'Name') {
    $script:View.SortDescriptions.Add((New-Object System.ComponentModel.SortDescription($prop, [System.ComponentModel.ListSortDirection]::Ascending)))
}
$script:View.Filter = [Predicate[object]] { param($o) Test-EntryMatchesFilter $o $script:FilterText }
$ui.ScriptList.ItemsSource = $script:Items

function Update-Grouping {
    $hasGroups = $false
    foreach ($i in $script:Items) { if ($i.Group) { $hasGroups = $true; break } }
    $gd = $script:View.GroupDescriptions
    if ($hasGroups -and $gd.Count -eq 0) {
        $gd.Add((New-Object System.Windows.Data.PropertyGroupDescription('DisplayGroup')))
    } elseif (-not $hasGroups -and $gd.Count -gt 0) {
        $gd.Clear()
    }
}

function Update-View {
    param([ScriptsDashboard.ScriptEntry]$Select)
    Update-Grouping
    $script:View.Refresh()
    foreach ($i in $script:Items) { $i.Refresh() }

    $total = $script:Items.Count
    $visible = $ui.ScriptList.Items.Count
    $ui.HeaderCount.Text = if ($total -gt 0) { [string]$total } else { '' }

    if ($total -eq 0) {
        $ui.EmptyIcon.Text = Get-Glyph 0xE8B7
        $ui.EmptyText.Text = "Здесь пока пусто.`nПеретащите сюда .ps1-файлы, папку со скриптами`nили ярлыки с рабочего стола — или нажмите «+»."
        $ui.EmptyState.Visibility = 'Visible'
    } elseif ($visible -eq 0) {
        $ui.EmptyIcon.Text = Get-Glyph 0xE721
        $ui.EmptyText.Text = 'Ничего не найдено'
        $ui.EmptyState.Visibility = 'Visible'
    } else {
        $ui.EmptyState.Visibility = 'Collapsed'
    }

    if ($Select -and $ui.ScriptList.Items.Contains($Select)) {
        $ui.ScriptList.SelectedItem = $Select
        $ui.ScriptList.ScrollIntoView($Select)
    }
}

function Get-ActiveEntry {
    $sel = $ui.ScriptList.SelectedItem
    if ($sel) { return $sel }
    if ($ui.ScriptList.Items.Count -gt 0) { return $ui.ScriptList.Items[0] }
    $null
}

function Move-Selection {
    param([int]$Delta)
    $count = $ui.ScriptList.Items.Count
    if ($count -eq 0) { return }
    $i = [Math]::Max(0, [Math]::Min($count - 1, $ui.ScriptList.SelectedIndex + $Delta))
    $ui.ScriptList.SelectedIndex = $i
    $ui.ScriptList.ScrollIntoView($ui.ScriptList.SelectedItem)
}

#endregion

#region Запуск и отслеживание процессов

function Invoke-Entry {
    param([ScriptsDashboard.ScriptEntry]$Entry, [string]$ExtraArguments, [switch]$AsAdmin)
    if (-not $Entry) { return }
    if (-not $Entry.FileExists) {
        if (-not (Confirm-Action "Файл не найден:`n$($Entry.ExpandedScriptPath)`n`nВсё равно попробовать запустить?" 'Warning')) { return }
    }
    try {
        $proc = Start-ScriptEntry -Entry $Entry -ExtraArguments $ExtraArguments -AsAdmin:$AsAdmin
    } catch {
        if (Test-UserCancelledError $_) { Set-Status "Запуск «$($Entry.Name)» отменён"; return }
        Show-Error "Не удалось запустить «$($Entry.Name)»" $_
        return
    }
    $Entry.LastRun = Get-Date
    $Entry.LastExitCode = $null
    if ($proc) {
        $Entry.RunningCount = $Entry.RunningCount + 1
        [void]$script:Running.Add([pscustomobject]@{ Entry = $Entry; Process = $proc })
    }
    Save-State
    Set-Status "Запущен: $($Entry.Name)"
}

function Watch-Processes {
    if ($script:Running.Count -eq 0) { return }
    $changed = $false
    foreach ($r in @($script:Running)) {
        $exited = $true
        try { $exited = $r.Process.HasExited } catch { $exited = $true }
        if (-not $exited) { continue }

        $code = $null
        try { $code = $r.Process.ExitCode } catch { $code = $null }
        try { $r.Process.Dispose() } catch { }
        $script:Running.Remove($r)

        $e = $r.Entry
        $e.RunningCount = $e.RunningCount - 1
        if ($null -ne $code) { $e.LastExitCode = [int]$code }
        $changed = $true

        $failed = ($null -ne $code -and $code -ne 0 -and $code -ne [ScriptsDashboard.ScriptEntry]::ConsoleClosedCode)
        if ($failed) { Set-Status "«$($e.Name)» завершился с кодом $code" }
        else { Set-Status "«$($e.Name)» завершён" }
        if ($script:Settings.NotifyOnExit -and ($failed -or $e.IsHidden) -and $script:Tray) {
            if ($failed) { $script:Tray.ShowBalloonTip(5000, $e.Name, "Завершился с кодом $code", [System.Windows.Forms.ToolTipIcon]::Warning) }
            else { $script:Tray.ShowBalloonTip(3000, $e.Name, 'Выполнение завершено', [System.Windows.Forms.ToolTipIcon]::Info) }
        }
    }
    if ($changed) { Save-State }
}

#endregion

#region Добавление, изменение, удаление

function Get-NextOrder {
    $max = -1
    foreach ($i in $script:Items) { if ($i.Order -gt $max) { $max = $i.Order } }
    $max + 1
}

function Add-Entries {
    <# Добавляет файлы (.ps1/.bat/… и ярлыки .lnk). Возвращает добавленные записи. #>
    param([string[]]$Paths)
    $files = @(Resolve-DroppedPaths $Paths)
    $added = New-Object System.Collections.Generic.List[object]
    $shortcuts = New-Object System.Collections.Generic.List[string]
    $skipped = 0
    $errors = New-Object System.Collections.Generic.List[string]

    foreach ($f in $files) {
        try {
            $isLnk = [IO.Path]::GetExtension($f) -ieq '.lnk'
            if ($isLnk) { $entry = Import-ShortcutFile -Path $f -Settings $script:Settings }
            else { $entry = New-ScriptEntry -Path $f -Settings $script:Settings }

            if ($isLnk) { $shortcuts.Add($f) }
            if (Test-DuplicateEntry -Entry $entry -Existing @($script:Items)) { $skipped++; continue }

            $entry.Order = Get-NextOrder
            $script:Items.Add($entry)
            $added.Add($entry)
        } catch {
            $errors.Add(('{0}: {1}' -f [IO.Path]::GetFileName($f), $_.Exception.Message))
        }
    }

    if ($files.Count -gt 0) {
        $script:Settings.LastFolder = [IO.Path]::GetDirectoryName($files[-1])
    }
    $last = $null
    if ($added.Count -gt 0) { $last = $added[$added.Count - 1] }
    Update-View -Select $last
    Save-State

    $parts = @("Добавлено: $($added.Count)")
    if ($skipped) { $parts += "уже были в списке: $skipped" }
    if ($errors.Count) { $parts += "ошибок: $($errors.Count)" }
    if ($files.Count -eq 0) { $parts = @('Подходящих файлов не найдено') }
    Set-Status ($parts -join ', ')

    if ($errors.Count) { Show-Error 'Некоторые файлы добавить не удалось' ($errors -join "`n") }

    if ($shortcuts.Count -gt 0) {
        $q = "Ярлыков импортировано: $($shortcuts.Count).`n`nПереместить исходные ярлыки в корзину, чтобы освободить рабочий стол?"
        if (Confirm-Action $q) {
            $failedDel = 0
            foreach ($s in $shortcuts) { try { Remove-ToRecycleBin $s } catch { $failedDel++ } }
            if ($failedDel) { Set-Status "Не удалось удалить ярлыков: $failedDel (возможно, нужны права администратора)" }
            else { Set-Status "Ярлыки перемещены в корзину: $($shortcuts.Count)" }
        }
    }
    $added.ToArray()
}

function Get-InitialFolder {
    $f = [string]$script:Settings.LastFolder
    if ($f -and (Test-Path -LiteralPath $f -PathType Container)) { return $f }
    [Environment]::GetFolderPath('MyDocuments')
}

function Add-ViaDialog {
    $dlg = New-Object Microsoft.Win32.OpenFileDialog
    $dlg.Title = 'Добавить скрипты'
    $dlg.Filter = 'Скрипты и ярлыки (*.ps1;*.bat;*.cmd;*.lnk)|*.ps1;*.bat;*.cmd;*.lnk|Скрипты PowerShell (*.ps1)|*.ps1|Все файлы (*.*)|*.*'
    $dlg.Multiselect = $true
    $dlg.DereferenceLinks = $false
    $dlg.InitialDirectory = Get-InitialFolder
    if (-not $dlg.ShowDialog($script:Window)) { return }

    $names = $dlg.FileNames
    if ($names.Count -eq 1 -and [IO.Path]::GetExtension($names[0]) -ine '.lnk') {
        # Один файл — сразу показываем настройки
        $entry = New-ScriptEntry -Path $names[0] -Settings $script:Settings
        $script:Settings.LastFolder = [IO.Path]::GetDirectoryName($names[0])
        if (Show-EditDialog -Entry $entry -IsNew) { Add-NewEntry $entry }
    } else {
        [void](Add-Entries $names)
    }
}

function Add-NewEntry {
    param([ScriptsDashboard.ScriptEntry]$Entry)
    $Entry.Order = Get-NextOrder
    $script:Items.Add($Entry)
    Update-View -Select $Entry
    Save-State
    Set-Status "Добавлен: $($Entry.Name)"
}

function Add-ManualEntry {
    $entry = New-ScriptEntry -Settings $script:Settings
    if (Show-EditDialog -Entry $entry -IsNew) { Add-NewEntry $entry }
}

function Import-ShortcutsViaDialog {
    $dlg = New-Object Microsoft.Win32.OpenFileDialog
    $dlg.Title = 'Импорт ярлыков'
    $dlg.Filter = 'Ярлыки (*.lnk)|*.lnk'
    $dlg.Multiselect = $true
    $dlg.DereferenceLinks = $false
    $dlg.InitialDirectory = [Environment]::GetFolderPath('Desktop')
    if ($dlg.ShowDialog($script:Window)) { [void](Add-Entries $dlg.FileNames) }
}

function Edit-Entry {
    param([ScriptsDashboard.ScriptEntry]$Entry)
    if (-not $Entry) { return }
    if (Show-EditDialog -Entry $Entry) {
        Update-View -Select $Entry
        Save-State
        Set-Status "Сохранено: $($Entry.Name)"
    }
}

function Remove-Entry {
    param([ScriptsDashboard.ScriptEntry]$Entry)
    if (-not $Entry) { return }
    if (-not (Confirm-Action "Убрать «$($Entry.Name)» из списка?`n`nСам файл скрипта не удаляется.")) { return }
    $idx = $ui.ScriptList.SelectedIndex
    [void]$script:Items.Remove($Entry)
    Update-View
    if ($ui.ScriptList.Items.Count -gt 0) { $ui.ScriptList.SelectedIndex = [Math]::Min([Math]::Max(0, $idx), $ui.ScriptList.Items.Count - 1) }
    Save-State
    Set-Status "Удалён из списка: $($Entry.Name)"
}

function Copy-Entry {
    param([ScriptsDashboard.ScriptEntry]$Entry)
    $c = Copy-ScriptEntry -Entry $Entry
    $c.Name = "$($Entry.Name) (копия)"
    $c.Order = $Entry.Order
    # копия встаёт сразу после оригинала
    foreach ($i in $script:Items) { if ($i.Group -eq $Entry.Group -and $i.Order -gt $Entry.Order) { $i.Order = $i.Order + 1 } }
    $c.Order = $Entry.Order + 1
    $script:Items.Add($c)
    Update-View -Select $c
    Save-State
}

function Move-Entry {
    param([ScriptsDashboard.ScriptEntry]$Entry, [int]$Delta)
    $peers = @($script:Items | Where-Object { $_.Group -eq $Entry.Group } | Sort-Object Order, Name)
    for ($k = 0; $k -lt $peers.Count; $k++) { $peers[$k].Order = $k }
    $i = [array]::IndexOf($peers, $Entry)
    $j = $i + $Delta
    if ($i -lt 0 -or $j -lt 0 -or $j -ge $peers.Count) { return }
    $peers[$i].Order = $j
    $peers[$j].Order = $i
    Update-View -Select $Entry
    Save-State
}

function Open-EntryFolder {
    param([ScriptsDashboard.ScriptEntry]$Entry)
    $p = $Entry.ExpandedScriptPath
    if ($p -and (Test-Path -LiteralPath $p -PathType Leaf)) {
        Start-Process -FilePath 'explorer.exe' -ArgumentList "/select,`"$p`""
        return
    }
    $d = if ($p) { [IO.Path]::GetDirectoryName($p) } else { '' }
    if ($d -and (Test-Path -LiteralPath $d)) { Start-Process -FilePath 'explorer.exe' -ArgumentList "`"$d`"" }
    else { Set-Status 'Папка не найдена' }
}

function Copy-EntryCommand {
    param([ScriptsDashboard.ScriptEntry]$Entry)
    $info = Get-EntryLaunchInfo -Entry $Entry
    [System.Windows.Clipboard]::SetText($info.CommandLine)
    Set-Status 'Команда скопирована в буфер обмена'
}

function Invoke-EntryWithParameters {
    param([ScriptsDashboard.ScriptEntry]$Entry)
    $r = Show-FormDialog -Title "Запуск — $($Entry.Name)" -OkText 'Запустить' -Fields @(
        @{ Key = 'Extra'; Label = 'Дополнительные аргументы (добавятся в конец строки запуска)'; Value = ''; Mono = $true
           Hint = 'Например: -Verbose  или  -Path "D:\Backup"' }
    )
    if ($null -ne $r) { Invoke-Entry -Entry $Entry -ExtraArguments $r.Extra }
}

#endregion

#region Простой диалог с полями

function Show-FormDialog {
    <# Fields: @{ Key; Label; Value; Hint; Mono }. Возвращает hashtable Key->Text или $null при отмене. #>
    param([string]$Title, [object[]]$Fields, [string]$OkText = 'Сохранить')
    $w = New-Object System.Windows.Window
    $w.Title = $Title
    $w.Width = 560
    $w.SizeToContent = 'Height'
    $w.ResizeMode = 'NoResize'
    $w.ShowInTaskbar = $false
    $w.UseLayoutRounding = $true
    $w.FontFamily = 'Segoe UI'
    $w.FontSize = 13
    $w.Background = $script:App.FindResource('BgBrush')
    $w.Foreground = $script:App.FindResource('TextBrush')
    if ($script:WindowIcon) { $w.Icon = $script:WindowIcon }
    if ($script:Window.IsVisible) { $w.Owner = $script:Window; $w.WindowStartupLocation = 'CenterOwner' }
    else { $w.WindowStartupLocation = 'CenterScreen' }
    Enable-DarkTitleBar $w

    $panel = New-Object System.Windows.Controls.StackPanel
    $panel.Margin = '22,8,22,20'
    $boxes = @{}
    $first = $null
    foreach ($f in $Fields) {
        $lbl = New-Object System.Windows.Controls.TextBlock
        $lbl.Text = $f.Label
        $lbl.Style = $script:App.FindResource('FieldLabel')
        [void]$panel.Children.Add($lbl)

        $tb = New-Object System.Windows.Controls.TextBox
        $tb.Text = [string]$f.Value
        if ($f.Mono) { $tb.FontFamily = $script:App.FindResource('MonoFont'); $tb.FontSize = 12.5 }
        [void]$panel.Children.Add($tb)
        $boxes[$f.Key] = $tb
        if (-not $first) { $first = $tb }

        if ($f.Hint) {
            $h = New-Object System.Windows.Controls.TextBlock
            $h.Text = $f.Hint
            $h.Style = $script:App.FindResource('Hint')
            [void]$panel.Children.Add($h)
        }
    }

    $buttons = New-Object System.Windows.Controls.StackPanel
    $buttons.Orientation = 'Horizontal'
    $buttons.HorizontalAlignment = 'Right'
    $buttons.Margin = '0,20,0,0'
    $cancel = New-Object System.Windows.Controls.Button
    $cancel.Content = 'Отмена'
    $cancel.IsCancel = $true
    $cancel.Margin = '0,0,8,0'
    $cancel.Style = $script:App.FindResource('DialogButton')
    $ok = New-Object System.Windows.Controls.Button
    $ok.Content = $OkText
    $ok.IsDefault = $true
    $ok.Style = $script:App.FindResource('PrimaryButton')
    $ok.add_Click({ $w.DialogResult = $true })
    [void]$buttons.Children.Add($cancel)
    [void]$buttons.Children.Add($ok)
    [void]$panel.Children.Add($buttons)
    $w.Content = $panel

    $w.add_ContentRendered({
        if ($first) { [void]$first.Focus(); $first.SelectAll() }
        if ($script:SmokeTest) { $w.DialogResult = $true }
    })

    if (-not $w.ShowDialog()) { return $null }
    $result = @{}
    foreach ($k in $boxes.Keys) { $result[$k] = $boxes[$k].Text }
    $result
}

#endregion

#region Окно настройки записи

function Show-EditDialog {
    param([Parameter(Mandatory)][ScriptsDashboard.ScriptEntry]$Entry, [switch]$IsNew)

    $dlg = Read-XamlFile 'EditWindow.xaml'
    $c = Get-ControlMap $dlg @(
        'NameBox', 'GroupText', 'GroupPick', 'ScriptBox', 'BrowseScript', 'ScriptWarn',
        'ExeBox', 'ExePick', 'ArgsBox', 'ResetArgs', 'SwitchPanel', 'ChkNoExit', 'ChkNoProfile', 'ChkBypass',
        'WdBox', 'BrowseWd', 'WsNormal', 'WsMin', 'WsMax', 'WsHidden', 'ChkAdmin', 'DescBox',
        'PreviewBox', 'CopyPreview', 'TestRun', 'CancelBtn', 'SaveBtn')
    if ($script:WindowIcon) { $dlg.Icon = $script:WindowIcon }
    if ($script:Window.IsVisible) { $dlg.Owner = $script:Window } else { $dlg.WindowStartupLocation = 'CenterScreen' }
    # На небольших экранах окно не должно вылезать за рабочую область — поля прокрутятся, кнопки останутся видны
    $dlg.MaxHeight = [Math]::Max(400, [System.Windows.SystemParameters]::WorkArea.Height - 24)
    Enable-DarkTitleBar $dlg
    $dlg.Title = if ($IsNew) { 'Новый скрипт' } else { "Настройка — $($Entry.Name)" }

    # Черновик: всё редактирование идёт в копию, в оригинал — только по «Сохранить»
    $draft = Copy-ScriptEntry -Entry $Entry -KeepId
    $state = @{ AutoName = $Entry.Name }

    $c.NameBox.Text = $Entry.Name
    $c.GroupText.Text = $Entry.Group
    $c.ScriptBox.Text = $Entry.ScriptPath
    $c.ExeBox.Text = $Entry.Executable
    $c.ArgsBox.Text = $Entry.Arguments
    $c.WdBox.Text = $Entry.WorkingDirectory
    $c.ChkAdmin.IsChecked = $Entry.RunAsAdmin
    $c.DescBox.Text = $Entry.Description
    switch ($Entry.WindowStyle) {
        'Minimized' { $c.WsMin.IsChecked = $true }
        'Maximized' { $c.WsMax.IsChecked = $true }
        'Hidden' { $c.WsHidden.IsChecked = $true }
        default { $c.WsNormal.IsChecked = $true }
    }

    function Get-DialogWindowStyle {
        if ($c.WsMin.IsChecked) { return 'Minimized' }
        if ($c.WsMax.IsChecked) { return 'Maximized' }
        if ($c.WsHidden.IsChecked) { return 'Hidden' }
        'Normal'
    }

    function Update-Draft {
        $draft.Name = $c.NameBox.Text.Trim()
        $draft.Group = $c.GroupText.Text
        $draft.ScriptPath = $c.ScriptBox.Text.Trim().Trim('"')
        $draft.Executable = $c.ExeBox.Text.Trim()
        $draft.Arguments = $c.ArgsBox.Text.Trim()
        $draft.WorkingDirectory = $c.WdBox.Text.Trim()
        $draft.WindowStyle = Get-DialogWindowStyle
        $draft.RunAsAdmin = [bool]$c.ChkAdmin.IsChecked
        $draft.Description = $c.DescBox.Text.Trim()
    }

    function Update-Preview {
        Update-Draft
        $isPs = Test-IsPowerShellHost $draft.Executable
        $c.SwitchPanel.IsEnabled = $isPs
        $c.ChkNoExit.IsChecked = $isPs -and (Test-ArgumentSwitch $draft.Arguments 'NoExit')
        $c.ChkNoProfile.IsChecked = $isPs -and (Test-ArgumentSwitch $draft.Arguments 'NoProfile')
        $c.ChkBypass.IsChecked = $isPs -and (Test-ArgumentSwitch $draft.Arguments 'Bypass')
        $c.ScriptWarn.Visibility = if ($draft.FileExists) { 'Collapsed' } else { 'Visible' }
        try {
            $info = Get-EntryLaunchInfo -Entry $draft
            $lines = @()
            if ($info.Verb -eq 'runas') { $lines += '[от имени администратора]' }
            $lines += $info.CommandLine
            $lines += "в папке: $($info.WorkingDirectory)"
            $c.PreviewBox.Text = $lines -join "`n"
        } catch {
            $c.PreviewBox.Text = "Ошибка: $($_.Exception.Message)"
        }
    }

    function Set-Switch([string]$Name, $CheckBox) {
        $c.ArgsBox.Text = Set-ArgumentSwitch -Arguments $c.ArgsBox.Text -Switch $Name -Enabled ([bool]$CheckBox.IsChecked)
    }

    function Open-PickerMenu($Target, [object[]]$Items) {
        $menu = New-Object System.Windows.Controls.ContextMenu
        foreach ($it in $Items) {
            if ($it -eq '-') { [void]$menu.Items.Add((New-Object System.Windows.Controls.Separator)); continue }
            $mi = New-Object System.Windows.Controls.MenuItem
            $mi.Header = $it.Header
            $mi.Tag = $it
            $mi.add_Click({ param($s, $e) Invoke-Safe { & $s.Tag.Action } })
            [void]$menu.Items.Add($mi)
        }
        $menu.PlacementTarget = $Target
        $menu.Placement = 'Bottom'
        $menu.IsOpen = $true
    }

    function Set-Executable([string]$Exe) {
        $wasPs = Test-IsPowerShellHost $c.ExeBox.Text
        $c.ExeBox.Text = $Exe
        $isPs = Test-IsPowerShellHost $Exe
        if ($isPs -and -not $wasPs) { $c.ArgsBox.Text = $script:Settings.DefaultArguments }
        elseif ($Exe -eq 'cmd.exe') { $c.ArgsBox.Text = '/c "{script}"' }
        elseif ($Exe -eq '{script}' -and $wasPs) { $c.ArgsBox.Text = '' }
    }

    # --- события ---
    foreach ($tb in @($c.NameBox, $c.GroupText, $c.ScriptBox, $c.ExeBox, $c.ArgsBox, $c.WdBox, $c.DescBox)) {
        $tb.add_TextChanged({ Invoke-Safe { Update-Preview } })
    }
    foreach ($rb in @($c.WsNormal, $c.WsMin, $c.WsMax, $c.WsHidden, $c.ChkAdmin)) {
        $rb.add_Click({ Invoke-Safe { Update-Preview } })
    }
    $c.ChkNoExit.add_Click({ Invoke-Safe { Set-Switch 'NoExit' $c.ChkNoExit } })
    $c.ChkNoProfile.add_Click({ Invoke-Safe { Set-Switch 'NoProfile' $c.ChkNoProfile } })
    $c.ChkBypass.add_Click({ Invoke-Safe { Set-Switch 'Bypass' $c.ChkBypass } })

    $c.ResetArgs.add_Click({
        Invoke-Safe {
            if (Test-IsPowerShellHost $c.ExeBox.Text) { $c.ArgsBox.Text = $script:Settings.DefaultArguments }
            else {
                $tmp = New-ScriptEntry -Path $(if ($c.ScriptBox.Text.Trim()) { $c.ScriptBox.Text } else { $null }) -Settings $script:Settings
                $c.ExeBox.Text = $tmp.Executable
                $c.ArgsBox.Text = $tmp.Arguments
            }
        }
    })

    $c.BrowseScript.add_Click({
        Invoke-Safe {
            $ofd = New-Object Microsoft.Win32.OpenFileDialog
            $ofd.Title = 'Файл скрипта'
            $ofd.Filter = 'Скрипты PowerShell (*.ps1)|*.ps1|Все файлы (*.*)|*.*'
            $cur = $draft.ExpandedScriptPath
            if ($cur -and (Test-Path -LiteralPath ([IO.Path]::GetDirectoryName($cur)))) { $ofd.InitialDirectory = [IO.Path]::GetDirectoryName($cur) }
            else { $ofd.InitialDirectory = Get-InitialFolder }
            if ($ofd.ShowDialog($dlg)) {
                $c.ScriptBox.Text = $ofd.FileName
                $base = [IO.Path]::GetFileNameWithoutExtension($ofd.FileName)
                if (-not $c.NameBox.Text.Trim() -or $c.NameBox.Text -eq $state.AutoName) {
                    $c.NameBox.Text = $base
                    $state.AutoName = $base
                }
            }
        }
    })

    $c.BrowseWd.add_Click({
        Invoke-Safe {
            $fbd = New-Object System.Windows.Forms.FolderBrowserDialog
            $fbd.Description = 'Рабочая папка'
            $cur = Expand-EntryTemplate $c.WdBox.Text $draft
            if ($cur -and (Test-Path -LiteralPath $cur)) { $fbd.SelectedPath = $cur }
            if ($fbd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { $c.WdBox.Text = $fbd.SelectedPath }
        }
    })

    $c.ExePick.add_Click({
        Invoke-Safe {
            Open-PickerMenu $c.ExePick @(
                @{ Header = 'powershell.exe — Windows PowerShell 5.1'; Action = { Set-Executable 'powershell.exe' } },
                @{ Header = 'pwsh.exe — PowerShell 7'; Action = { Set-Executable 'pwsh.exe' } },
                @{ Header = 'cmd.exe — командная строка'; Action = { Set-Executable 'cmd.exe' } },
                @{ Header = 'Открыть файл напрямую ({script})'; Action = { Set-Executable '{script}' } },
                '-',
                @{ Header = 'Другая программа…'; Action = {
                        $ofd = New-Object Microsoft.Win32.OpenFileDialog
                        $ofd.Filter = 'Программы (*.exe)|*.exe|Все файлы (*.*)|*.*'
                        if ($ofd.ShowDialog($dlg)) { Set-Executable $ofd.FileName }
                    } }
            )
        }
    })

    $c.GroupPick.add_Click({
        Invoke-Safe {
            $groups = @($script:Items | ForEach-Object { $_.Group } | Where-Object { $_ } | Sort-Object -Unique)
            $list = @(@{ Header = '(без группы)'; Action = { $c.GroupText.Text = '' } })
            foreach ($g in $groups) {
                $list += @{ Header = $g; Action = [scriptblock]::Create("`$c.GroupText.Text = '$($g.Replace("'", "''"))'") }
            }
            Open-PickerMenu $c.GroupPick $list
        }
    })

    $c.CopyPreview.add_Click({
        Invoke-Safe {
            Update-Draft
            [System.Windows.Clipboard]::SetText((Get-EntryLaunchInfo -Entry $draft).CommandLine)
        }
    })

    $c.TestRun.add_Click({
        Invoke-Safe -Context 'Не удалось запустить' {
            Update-Draft
            try { [void](Start-ScriptEntry -Entry $draft) }
            catch { if (-not (Test-UserCancelledError $_)) { throw } }
        }
    })

    $c.SaveBtn.add_Click({
        Invoke-Safe {
            Update-Draft
            if (-not $draft.Name) {
                if ($draft.ExpandedScriptPath) { $draft.Name = [IO.Path]::GetFileNameWithoutExtension($draft.ExpandedScriptPath) }
                else { $c.NameBox.Focus(); return }
            }
            if (-not $draft.ScriptPath -and -not $draft.Executable) {
                [void][System.Windows.MessageBox]::Show($dlg, 'Укажите файл скрипта или программу запуска.', 'Scripts Dashboard', 'OK', 'Warning')
                return
            }
            Copy-ScriptEntryFields -Source $draft -Target $Entry
            $dlg.DialogResult = $true
        }
    })

    $dlg.add_ContentRendered({
        [void]$c.NameBox.Focus()
        $c.NameBox.SelectAll()
        if ($script:SmokeTest) {
            Save-WindowImage $dlg 'edit'
            $dlg.DialogResult = $false
        }
    })

    $null = Update-Preview
    $result = $dlg.ShowDialog()
    return ($result -eq $true)
}

#endregion

#region Меню

# Меню записи (кнопка «…» и правый клик)
$script:ItemMenu = New-Object System.Windows.Controls.ContextMenu
$miRun = New-MenuItem 'Запустить' (Get-Glyph 0xE768) { Invoke-Safe { Invoke-Entry $script:MenuEntry } } 'Enter'
$miAdmin = New-MenuItem 'Запустить от имени администратора' (Get-Glyph 0xEA18) { Invoke-Safe { Invoke-Entry $script:MenuEntry -AsAdmin } }
$miParams = New-MenuItem 'Запустить с параметрами…' (Get-Glyph 0xE756) { Invoke-Safe { Invoke-EntryWithParameters $script:MenuEntry } }
$miEdit = New-MenuItem 'Изменить запуск…' (Get-Glyph 0xE70F) { Invoke-Safe { Edit-Entry $script:MenuEntry } } 'F2'
$miCopy = New-MenuItem 'Дублировать' (Get-Glyph 0xE8C8) { Invoke-Safe { Copy-Entry $script:MenuEntry } }
$miUp = New-MenuItem 'Выше' (Get-Glyph 0xE74A) { Invoke-Safe { Move-Entry $script:MenuEntry -1 } } 'Alt+↑'
$miDown = New-MenuItem 'Ниже' (Get-Glyph 0xE74B) { Invoke-Safe { Move-Entry $script:MenuEntry 1 } } 'Alt+↓'
$miFolder = New-MenuItem 'Открыть папку скрипта' (Get-Glyph 0xE838) { Invoke-Safe { Open-EntryFolder $script:MenuEntry } }
$miCmd = New-MenuItem 'Скопировать команду запуска' (Get-Glyph 0xE943) { Invoke-Safe { Copy-EntryCommand $script:MenuEntry } }
$miDel = New-MenuItem 'Убрать из списка' (Get-Glyph 0xE74D) { Invoke-Safe { Remove-Entry $script:MenuEntry } } 'Del'
foreach ($x in @($miRun, $miAdmin, $miParams, '-', $miEdit, $miCopy, $miUp, $miDown, '-', $miFolder, $miCmd, '-', $miDel)) {
    if ($x -eq '-') { [void]$script:ItemMenu.Items.Add((New-Object System.Windows.Controls.Separator)) }
    else { [void]$script:ItemMenu.Items.Add($x) }
}

function Open-ItemMenu {
    param([ScriptsDashboard.ScriptEntry]$Entry, $Target, [switch]$AtMouse)
    $script:MenuEntry = $Entry
    $miAdmin.Visibility = if ($Entry.RunAsAdmin) { 'Collapsed' } else { 'Visible' }
    $script:ItemMenu.PlacementTarget = $Target
    $script:ItemMenu.Placement = if ($AtMouse) { 'MousePoint' } else { 'Bottom' }
    $script:ItemMenu.IsOpen = $true
}

# Меню настроек (шестерёнка)
$script:SettingsMenu = New-Object System.Windows.Controls.ContextMenu
$miTop = New-MenuItem 'Поверх всех окон' '' { Invoke-Safe { Set-Topmost (-not [bool]$script:Settings.Topmost) } }
$miTray = New-MenuItem 'Крестик сворачивает в трей' '' { Invoke-Safe { $script:Settings.CloseToTray = -not [bool]$script:Settings.CloseToTray; Save-State } }
$miNotify = New-MenuItem 'Уведомления о завершении (скрытые и с ошибкой)' '' { Invoke-Safe { $script:Settings.NotifyOnExit = -not [bool]$script:Settings.NotifyOnExit; Save-State } }
$miAuto = New-MenuItem 'Запускать вместе с Windows' '' {
    Invoke-Safe -Context 'Не удалось изменить автозагрузку' {
        $on = -not (Test-DashboardAutoStart)
        Set-DashboardAutoStart -Enabled $on -AppRoot $AppRoot
        Set-Status $(if ($on) { 'Добавлено в автозагрузку (стартует свернутой в трей)' } else { 'Убрано из автозагрузки' })
    }
}
$miManual = New-MenuItem 'Добавить команду вручную…' (Get-Glyph 0xE756) { Invoke-Safe { Add-ManualEntry } }
$miTemplate = New-MenuItem 'Шаблон запуска по умолчанию…' (Get-Glyph 0xE70F) { Invoke-Safe { Edit-DefaultTemplate } }
$miConfig = New-MenuItem 'Открыть папку с настройками' (Get-Glyph 0xE838) {
    Invoke-Safe {
        Save-State
        Start-Process -FilePath 'explorer.exe' -ArgumentList "/select,`"$script:ConfigPath`""
    }
}
$miExit = New-MenuItem 'Выход' (Get-Glyph 0xE7E8) { Invoke-Safe { Request-Exit } }
foreach ($x in @($miTop, $miTray, $miNotify, $miAuto, '-', $miManual, $miTemplate, $miConfig, '-', $miExit)) {
    if ($x -eq '-') { [void]$script:SettingsMenu.Items.Add((New-Object System.Windows.Controls.Separator)) }
    else { [void]$script:SettingsMenu.Items.Add($x) }
}
$script:SettingsMenu.add_Opened({
    $miTop.IsChecked = [bool]$script:Settings.Topmost
    $miTray.IsChecked = [bool]$script:Settings.CloseToTray
    $miNotify.IsChecked = [bool]$script:Settings.NotifyOnExit
    $miAuto.IsChecked = (Test-DashboardAutoStart)
})

function Set-Topmost {
    param([bool]$On)
    $script:Settings.Topmost = $On
    $script:Window.Topmost = $On
    $ui.PinButton.IsChecked = $On
    Save-State
}

function Edit-DefaultTemplate {
    $r = Show-FormDialog -Title 'Шаблон запуска по умолчанию' -Fields @(
        @{ Key = 'Exe'; Label = 'Программа для .ps1'; Value = $script:Settings.DefaultExecutable; Mono = $true
           Hint = 'powershell.exe — Windows PowerShell 5.1, pwsh.exe — PowerShell 7' },
        @{ Key = 'Args'; Label = 'Аргументы'; Value = $script:Settings.DefaultArguments; Mono = $true
           Hint = '{script} — путь к файлу. Шаблон применяется к новым скриптам; уже добавленные не меняются.' },
        @{ Key = 'Wd'; Label = 'Рабочая папка'; Value = $script:Settings.DefaultWorkingDirectory; Mono = $true
           Hint = '{dir} — папка, где лежит скрипт' }
    )
    if ($null -eq $r) { return }
    if ($r.Exe.Trim()) { $script:Settings.DefaultExecutable = $r.Exe.Trim() }
    $script:Settings.DefaultArguments = $r.Args.Trim()
    $script:Settings.DefaultWorkingDirectory = $r.Wd.Trim()
    Save-State
    Set-Status 'Шаблон по умолчанию сохранён'
}

#endregion

#region Трей

$script:Tray = New-Object System.Windows.Forms.NotifyIcon
try { $script:Tray.Icon = New-Object System.Drawing.Icon($script:IconPath, [System.Windows.Forms.SystemInformation]::SmallIconSize) }
catch { $script:Tray.Icon = [System.Drawing.SystemIcons]::Application }
$script:Tray.Text = 'Scripts Dashboard'
$script:TrayMenu = New-Object System.Windows.Forms.ContextMenuStrip
$script:Tray.ContextMenuStrip = $script:TrayMenu

function New-TrayScriptItem {
    param([ScriptsDashboard.ScriptEntry]$Entry)
    $mi = New-Object System.Windows.Forms.ToolStripMenuItem($Entry.Name)
    $mi.Tag = $Entry
    if (-not $Entry.FileExists) { $mi.ForeColor = [System.Drawing.Color]::Firebrick; $mi.ToolTipText = 'Файл не найден' }
    elseif ($Entry.Description) { $mi.ToolTipText = $Entry.Description }
    $mi.add_Click({ param($s, $a) Invoke-Safe { Invoke-Entry $s.Tag } })
    $mi
}

function Update-TrayMenu {
    $m = $script:TrayMenu
    $m.Items.Clear()
    $open = New-Object System.Windows.Forms.ToolStripMenuItem('Открыть панель')
    $open.Font = New-Object System.Drawing.Font($open.Font, [System.Drawing.FontStyle]::Bold)
    $open.add_Click({ Invoke-Safe { Show-MainWindow } })
    [void]$m.Items.Add($open)
    [void]$m.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))

    $sorted = @($script:Items | Sort-Object GroupSortKey, Order, Name)
    if ($sorted.Count -eq 0) {
        $none = New-Object System.Windows.Forms.ToolStripMenuItem('(список пуст)')
        $none.Enabled = $false
        [void]$m.Items.Add($none)
    }
    $submenus = @{}
    foreach ($e in $sorted) {
        if (-not $e.Group) { [void]$m.Items.Add((New-TrayScriptItem $e)); continue }
        if (-not $submenus.ContainsKey($e.Group)) {
            $sub = New-Object System.Windows.Forms.ToolStripMenuItem($e.Group)
            $submenus[$e.Group] = $sub
            [void]$m.Items.Add($sub)
        }
        [void]$submenus[$e.Group].DropDownItems.Add((New-TrayScriptItem $e))
    }

    [void]$m.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
    $exit = New-Object System.Windows.Forms.ToolStripMenuItem('Выход')
    $exit.add_Click({ Invoke-Safe { Request-Exit } })
    [void]$m.Items.Add($exit)
}

$script:TrayMenu.add_Opening({ Invoke-Safe { Update-TrayMenu } })
$script:Tray.add_MouseClick({
    param($s, $e)
    if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) { Invoke-Safe { Show-MainWindow } }
})
Update-TrayMenu
$script:Tray.Visible = $true

#endregion

#region Показ / скрытие / выход

function Restore-WindowPlacement {
    $s = $script:Settings
    if ($null -eq $s.WindowWidth -or $null -eq $s.WindowHeight -or $null -eq $s.WindowLeft -or $null -eq $s.WindowTop) { return }
    $l = [double]$s.WindowLeft; $t = [double]$s.WindowTop; $w = [double]$s.WindowWidth; $h = [double]$s.WindowHeight
    $vsL = [System.Windows.SystemParameters]::VirtualScreenLeft
    $vsT = [System.Windows.SystemParameters]::VirtualScreenTop
    $vsW = [System.Windows.SystemParameters]::VirtualScreenWidth
    $vsH = [System.Windows.SystemParameters]::VirtualScreenHeight
    # Окно должно хотя бы частично попадать на экран (монитор могли отключить)
    if ($w -lt 300 -or $h -lt 250) { return }
    if ($l + 100 -gt $vsL + $vsW -or $l + $w - 100 -lt $vsL -or $t -lt $vsT - 10 -or $t + 60 -gt $vsT + $vsH) { return }
    $script:Window.WindowStartupLocation = 'Manual'
    $script:Window.Left = $l; $script:Window.Top = $t
    $script:Window.Width = $w; $script:Window.Height = $h
}

function Save-WindowPlacement {
    $w = $script:Window
    if (-not $w.IsLoaded) { return }
    $b = if ($w.WindowState -eq 'Normal') { New-Object System.Windows.Rect($w.Left, $w.Top, $w.ActualWidth, $w.ActualHeight) } else { $w.RestoreBounds }
    if ($b.IsEmpty -or $b.Width -le 0) { return }
    $script:Settings.WindowLeft = [Math]::Round($b.Left)
    $script:Settings.WindowTop = [Math]::Round($b.Top)
    $script:Settings.WindowWidth = [Math]::Round($b.Width)
    $script:Settings.WindowHeight = [Math]::Round($b.Height)
}

function Show-MainWindow {
    $w = $script:Window
    if (-not $w.IsVisible) { $w.Show() }
    if ($w.WindowState -eq 'Minimized') { $w.WindowState = 'Normal' }
    [void]$w.Activate()
    # Надёжно выводим на передний план
    $w.Topmost = $true
    $w.Topmost = [bool]$script:Settings.Topmost
    [void]$ui.SearchBox.Focus()
    $ui.SearchBox.SelectAll()
}

function Hide-MainWindow {
    Save-WindowPlacement
    Save-State
    $script:Window.Hide()
    if (-not $script:TrayHintShown -and -not $script:SmokeTest) {
        $script:TrayHintShown = $true
        $script:Tray.ShowBalloonTip(3000, 'Scripts Dashboard', 'Панель работает в трее. Щёлкните по значку, чтобы открыть; правый щелчок — быстрый запуск.', [System.Windows.Forms.ToolTipIcon]::Info)
    }
}

function Request-Exit {
    $script:ExitRequested = $true
    if ($script:Window.IsLoaded) { $script:Window.Close() } else { Exit-App }
}

function Exit-App {
    if ($script:Exited) { return }
    $script:Exited = $true
    try { $script:Timer.Stop() } catch { }
    Save-WindowPlacement
    Save-State
    try { $script:Tray.Visible = $false; $script:Tray.Dispose() } catch { }
    try { if ($script:Mutex) { $script:Mutex.ReleaseMutex(); $script:Mutex.Dispose() } } catch { }
    $script:App.Shutdown()
}

#endregion

#region События главного окна

$ui.AddButton.add_Click({ Invoke-Safe { Add-ViaDialog } })
$ui.ImportButton.add_Click({ Invoke-Safe { Import-ShortcutsViaDialog } })
$ui.PinButton.add_Click({ Invoke-Safe { Set-Topmost ([bool]$ui.PinButton.IsChecked) } })
$ui.MenuButton.add_Click({
    $script:SettingsMenu.PlacementTarget = $ui.MenuButton
    $script:SettingsMenu.Placement = 'Bottom'
    $script:SettingsMenu.IsOpen = $true
})
$ui.ClearSearchButton.add_Click({ $ui.SearchBox.Clear(); [void]$ui.SearchBox.Focus() })

$ui.SearchBox.add_TextChanged({
    Invoke-Safe {
        $script:FilterText = $ui.SearchBox.Text
        $empty = [string]::IsNullOrEmpty($ui.SearchBox.Text)
        $ui.SearchHint.Visibility = if ($empty) { 'Visible' } else { 'Collapsed' }
        $ui.ClearSearchButton.Visibility = if ($empty) { 'Collapsed' } else { 'Visible' }
        Update-View
        if (-not $empty -and $ui.ScriptList.Items.Count -gt 0) { $ui.ScriptList.SelectedIndex = 0 }
    }
})

# Кнопки внутри карточек
$ui.ScriptList.AddHandler([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent, [System.Windows.RoutedEventHandler] {
        param($s, $e)
        $b = $e.OriginalSource
        if ($b -isnot [System.Windows.Controls.Button]) { return }
        $entry = $b.DataContext
        if ($entry -isnot [ScriptsDashboard.ScriptEntry]) { return }
        $e.Handled = $true
        $ui.ScriptList.SelectedItem = $entry
        switch ([string]$b.Tag) {
            'run' { Invoke-Safe { Invoke-Entry $entry } }
            'edit' { Invoke-Safe { Edit-Entry $entry } }
            'more' { Invoke-Safe { Open-ItemMenu $entry $b } }
        }
    })

$ui.ScriptList.add_MouseDoubleClick({
    param($s, $e)
    if (Find-Ancestor $e.OriginalSource ([System.Windows.Controls.Primitives.ButtonBase])) { return }
    $item = Find-Ancestor $e.OriginalSource ([System.Windows.Controls.ListBoxItem])
    if ($item) { $e.Handled = $true; Invoke-Safe { Invoke-Entry $item.DataContext } }
})

$ui.ScriptList.add_PreviewMouseRightButtonUp({
    param($s, $e)
    $item = Find-Ancestor $e.OriginalSource ([System.Windows.Controls.ListBoxItem])
    if ($item) {
        $item.IsSelected = $true
        $e.Handled = $true
        Invoke-Safe { Open-ItemMenu $item.DataContext $ui.ScriptList -AtMouse }
    }
})

$script:Window.add_PreviewKeyDown({
    param($s, $e)
    $K = [System.Windows.Input.Key]
    $mods = [System.Windows.Input.Keyboard]::Modifiers
    $ctrl = ($mods -band [System.Windows.Input.ModifierKeys]::Control) -ne 0
    $alt = ($mods -band [System.Windows.Input.ModifierKeys]::Alt) -ne 0
    $key = $e.Key
    if ($key -eq $K::System) { $key = $e.SystemKey }   # с Alt WPF присылает Key.System
    $inSearch = $ui.SearchBox.IsKeyboardFocusWithin

    if ($ctrl -and $key -eq $K::F) { [void]$ui.SearchBox.Focus(); $ui.SearchBox.SelectAll(); $e.Handled = $true }
    elseif ($ctrl -and $key -eq $K::N) { $e.Handled = $true; Invoke-Safe { Add-ViaDialog } }
    elseif ($alt -and ($key -eq $K::Up -or $key -eq $K::Down)) {
        $sel = $ui.ScriptList.SelectedItem
        if ($sel) { $e.Handled = $true; Invoke-Safe { Move-Entry $sel $(if ($key -eq $K::Up) { -1 } else { 1 }) } }
    }
    elseif ($key -eq $K::Enter) {
        $entry = Get-ActiveEntry
        if ($entry) { $e.Handled = $true; Invoke-Safe { Invoke-Entry $entry } }
    }
    elseif ($key -eq $K::F2) {
        $sel = $ui.ScriptList.SelectedItem
        if ($sel) { $e.Handled = $true; Invoke-Safe { Edit-Entry $sel } }
    }
    elseif ($key -eq $K::Delete -and -not $inSearch) {
        $sel = $ui.ScriptList.SelectedItem
        if ($sel) { $e.Handled = $true; Invoke-Safe { Remove-Entry $sel } }
    }
    elseif ($inSearch -and $key -eq $K::Down) { Move-Selection 1; $e.Handled = $true }
    elseif ($inSearch -and $key -eq $K::Up) { Move-Selection -1; $e.Handled = $true }
    elseif ($key -eq $K::Escape) {
        $e.Handled = $true
        if ($ui.SearchBox.Text) { $ui.SearchBox.Clear(); [void]$ui.SearchBox.Focus() }
        elseif ($script:Settings.CloseToTray) { Invoke-Safe { Hide-MainWindow } }
    }
})

# Перетаскивание файлов в окно
$dragHandler = {
    param($s, $e)
    if ($e.Data.GetDataPresent([System.Windows.DataFormats]::FileDrop)) { $e.Effects = [System.Windows.DragDropEffects]::Copy }
    else { $e.Effects = [System.Windows.DragDropEffects]::None }
    $e.Handled = $true
}
$script:Window.add_DragEnter($dragHandler)
$script:Window.add_DragOver($dragHandler)
$script:Window.add_Drop({
    param($s, $e)
    if (-not $e.Data.GetDataPresent([System.Windows.DataFormats]::FileDrop)) { return }
    $script:PendingDrop = [string[]]$e.Data.GetData([System.Windows.DataFormats]::FileDrop)
    $e.Handled = $true
    # Даём Проводнику завершить drag&drop, а потом уже показываем вопросы
    [void]$script:Window.Dispatcher.BeginInvoke([Action] {
            $paths = $script:PendingDrop
            $script:PendingDrop = $null
            Invoke-Safe -Context 'Не удалось добавить файлы' { [void](Add-Entries $paths) }
        })
})

$script:Window.add_Activated({
    # Файлы могли появиться/пропасть, пока окно было неактивно
    foreach ($i in $script:Items) { $i.Refresh() }
})

$script:Window.add_Closing({
    param($s, $e)
    if (-not $script:ExitRequested -and $script:Settings.CloseToTray) {
        $e.Cancel = $true
        Invoke-Safe { Hide-MainWindow }
        return
    }
    Save-WindowPlacement
})
$script:Window.add_Closed({ Exit-App })

#endregion

#region Таймер: процессы и запросы «показаться»

$script:Timer = New-Object System.Windows.Threading.DispatcherTimer
$script:Timer.Interval = [TimeSpan]::FromMilliseconds(700)
$script:Timer.add_Tick({
    try {
        Watch-Processes
        if ($script:ShowEvent -and $script:ShowEvent.WaitOne(0)) { Show-MainWindow }
    } catch {
        Write-DashboardLog "Таймер: $($_.Exception.Message)"
    }
})
$script:Timer.Start()

#endregion

#region Обработка непойманных ошибок

$script:App.add_DispatcherUnhandledException({
    param($s, $e)
    $e.Handled = $true
    Show-Error 'Непредвиденная ошибка' $e.Exception.Message
})

#endregion

#region Старт

$ui.PinButton.IsChecked = [bool]$script:Settings.Topmost
$script:Window.Topmost = [bool]$script:Settings.Topmost
Restore-WindowPlacement
Update-View
if ($script:Config.Warning) { Set-Status $script:Config.Warning }
else { Set-Status "Скриптов в списке: $($script:Items.Count)" }

if ($script:SmokeTest) {
    # Прогоняем основные окна и выходим
    $smoke = New-Object System.Windows.Threading.DispatcherTimer
    $smoke.Interval = [TimeSpan]::FromMilliseconds(800)
    $smoke.add_Tick({
        $smoke.Stop()
        Invoke-Safe -Context 'Smoke: снимок' {
            if ($ui.ScriptList.Items.Count -gt 1) { $ui.ScriptList.SelectedIndex = 1 }
            Save-WindowImage $script:Window 'main'
        }
        Invoke-Safe -Context 'Smoke: окно настройки' {
            $tmp = if ($ui.ScriptList.Items.Count -gt 0) { $ui.ScriptList.Items[0] }
                   else { New-ScriptEntry -Path (Join-Path $AppRoot 'ScriptsDashboard.ps1') -Settings $script:Settings }
            [void](Show-EditDialog -Entry $tmp)
        }
        Invoke-Safe -Context 'Smoke: диалог полей' { [void](Show-FormDialog -Title 'Smoke' -Fields @(@{ Key = 'A'; Label = 'A'; Value = '1' })) }
        Invoke-Safe -Context 'Smoke: трей' { Update-TrayMenu }
        Invoke-Safe -Context 'Smoke: поиск' { $ui.SearchBox.Text = 'zzz-nothing'; $ui.SearchBox.Text = '' }
        Invoke-Safe -Context 'Smoke: меню записи' {
            if ($ui.ScriptList.Items.Count -gt 0) {
                Open-ItemMenu $ui.ScriptList.Items[0] $ui.ScriptList
                $script:ItemMenu.IsOpen = $false
            }
        }
        Invoke-Safe -Context 'Smoke: меню настроек' { $script:SettingsMenu.PlacementTarget = $ui.MenuButton; $script:SettingsMenu.IsOpen = $true; $script:SettingsMenu.IsOpen = $false }
        Request-Exit
    })
    $script:Window.Show()
    $smoke.Start()
} elseif ($Minimized) {
    # Остаёмся в трее; окно создастся при первом показе
} else {
    Show-MainWindow
}

[void]$script:App.Run()

if ($script:SmokeTest) {
    foreach ($m in $script:SmokeErrors) { [Console]::Error.WriteLine($m) }
    if ($script:SmokeErrors.Count -gt 0) { exit 1 }
    exit 0
}

#endregion
