# ScriptsDashboard.Core — логика без GUI: модель записи, конфиг, строка запуска, импорт ярлыков.
# Модуль не зависит от WPF, поэтому его можно тестировать отдельно.

#region Модель (C#)

if (-not ('ScriptsDashboard.ScriptEntry' -as [type])) {
    Add-Type -Language CSharp -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Globalization;
using System.IO;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;

namespace ScriptsDashboard
{
    public class ScriptEntry : INotifyPropertyChanged
    {
        public const int ConsoleClosedCode = -1073741510; // 0xC000013A: окно консоли закрыли крестиком / Ctrl+C

        public event PropertyChangedEventHandler PropertyChanged;

        protected void OnPropertyChanged(string name)
        {
            PropertyChangedEventHandler h = PropertyChanged;
            if (h != null) h(this, new PropertyChangedEventArgs(name));
        }

        private bool SetField<T>(ref T field, T value, [CallerMemberName] string name = null)
        {
            if (object.Equals(field, value)) return false;
            field = value;
            OnPropertyChanged(name);
            return true;
        }

        private static readonly string[] Palette = {
            "#4C8DFF", "#8E6CEF", "#D9609A", "#E8844A", "#CFA23A", "#3FAE84", "#2EA6BE", "#6E87A8"
        };

        private string _id = Guid.NewGuid().ToString("N");
        private string _name = "";
        private string _group = "";
        private string _scriptPath = "";
        private string _executable = "powershell.exe";
        private string _arguments = "";
        private string _workingDirectory = "{dir}";
        private string _windowStyle = "Normal";
        private bool _runAsAdmin;
        private string _description = "";
        private int _order;
        private DateTime? _lastRun;
        private int? _lastExitCode;
        private int _runningCount;

        public string Id
        {
            get { return _id; }
            set { SetField(ref _id, string.IsNullOrEmpty(value) ? Guid.NewGuid().ToString("N") : value); }
        }

        public string Name
        {
            get { return _name; }
            set { if (SetField(ref _name, value ?? "")) { OnPropertyChanged("Initial"); OnPropertyChanged("Color"); } }
        }

        public string Group
        {
            get { return _group; }
            set { if (SetField(ref _group, (value ?? "").Trim())) { OnPropertyChanged("DisplayGroup"); OnPropertyChanged("GroupSortKey"); } }
        }

        public string ScriptPath
        {
            get { return _scriptPath; }
            set
            {
                if (SetField(ref _scriptPath, value ?? ""))
                {
                    OnPropertyChanged("ExpandedScriptPath"); OnPropertyChanged("FileExists");
                    OnPropertyChanged("DisplayPath"); OnPropertyChanged("StatusText");
                }
            }
        }

        public string Executable
        {
            get { return _executable; }
            set { if (SetField(ref _executable, value ?? "")) OnPropertyChanged("DisplayPath"); }
        }

        public string Arguments
        {
            get { return _arguments; }
            set { SetField(ref _arguments, value ?? ""); }
        }

        public string WorkingDirectory
        {
            get { return _workingDirectory; }
            set { SetField(ref _workingDirectory, value ?? ""); }
        }

        /// <summary>Normal | Minimized | Maximized | Hidden</summary>
        public string WindowStyle
        {
            get { return _windowStyle; }
            set
            {
                string v = NormalizeWindowStyle(value);
                if (SetField(ref _windowStyle, v)) OnPropertyChanged("IsHidden");
            }
        }

        public bool RunAsAdmin
        {
            get { return _runAsAdmin; }
            set { SetField(ref _runAsAdmin, value); }
        }

        public string Description
        {
            get { return _description; }
            set { if (SetField(ref _description, value ?? "")) OnPropertyChanged("HasDescription"); }
        }

        public int Order
        {
            get { return _order; }
            set { SetField(ref _order, value); }
        }

        public DateTime? LastRun
        {
            get { return _lastRun; }
            set { if (SetField(ref _lastRun, value)) OnPropertyChanged("StatusText"); }
        }

        public int? LastExitCode
        {
            get { return _lastExitCode; }
            set { if (SetField(ref _lastExitCode, value)) { OnPropertyChanged("StatusText"); OnPropertyChanged("HasError"); } }
        }

        /// <summary>Сколько запущенных экземпляров сейчас отслеживается (не сохраняется).</summary>
        public int RunningCount
        {
            get { return _runningCount; }
            set
            {
                if (SetField(ref _runningCount, Math.Max(0, value)))
                {
                    OnPropertyChanged("IsRunning"); OnPropertyChanged("StatusText"); OnPropertyChanged("HasError");
                }
            }
        }

        // ---- вычисляемые свойства для интерфейса ----

        public bool IsRunning { get { return _runningCount > 0; } }
        public bool IsHidden { get { return _windowStyle == "Hidden"; } }
        public bool HasDescription { get { return _description.Trim().Length > 0; } }
        public string DisplayGroup { get { return _group.Length == 0 ? "Без группы" : _group; } }
        public string GroupSortKey { get { return _group.Length == 0 ? "" : "1" + _group.ToLowerInvariant(); } }

        public bool HasError
        {
            get
            {
                return !IsRunning && _lastExitCode.HasValue && _lastExitCode.Value != 0
                    && _lastExitCode.Value != ConsoleClosedCode;
            }
        }

        public string ExpandedScriptPath
        {
            get
            {
                string p = (_scriptPath ?? "").Trim().Trim('"');
                if (p.Length == 0) return "";
                return Environment.ExpandEnvironmentVariables(p);
            }
        }

        public bool FileExists
        {
            get
            {
                string p = ExpandedScriptPath;
                if (p.Length == 0) return true;
                try { return File.Exists(p) || Directory.Exists(p); } catch { return false; }
            }
        }

        public string DisplayPath
        {
            get
            {
                string p = ExpandedScriptPath;
                if (p.Length == 0) return _executable;
                string home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
                if (home.Length > 0 && p.StartsWith(home + "\\", StringComparison.OrdinalIgnoreCase))
                    return "~" + p.Substring(home.Length);
                return p;
            }
        }

        public string Initial
        {
            get
            {
                foreach (char c in _name)
                    if (char.IsLetterOrDigit(c)) return char.ToUpperInvariant(c).ToString();
                return "?";
            }
        }

        public string Color
        {
            get
            {
                int h = 17;
                foreach (char c in _name.ToLowerInvariant()) h = unchecked(h * 31 + c);
                return Palette[(h & 0x7fffffff) % Palette.Length];
            }
        }

        public string StatusText
        {
            get
            {
                if (IsRunning) return _runningCount > 1 ? "выполняется: " + _runningCount + " шт." : "выполняется…";
                if (!FileExists) return "файл не найден";
                if (!_lastRun.HasValue) return "ещё не запускался";
                string s = "запуск " + FormatWhen(_lastRun.Value, DateTime.Now);
                if (_lastExitCode.HasValue)
                {
                    int c = _lastExitCode.Value;
                    if (c == 0) s += " · успешно";
                    else if (c == ConsoleClosedCode) s += " · окно закрыто";
                    else s += " · код " + c.ToString(CultureInfo.InvariantCulture);
                }
                return s;
            }
        }

        /// <summary>Сообщить интерфейсу, что всё могло измениться (например, файл появился/пропал).</summary>
        public void Refresh() { OnPropertyChanged(string.Empty); }

        public static string NormalizeWindowStyle(string value)
        {
            string v = (value ?? "").Trim().ToLowerInvariant();
            switch (v)
            {
                case "hidden": return "Hidden";
                case "minimized": case "min": return "Minimized";
                case "maximized": case "max": return "Maximized";
                default: return "Normal";
            }
        }

        public static string FormatWhen(DateTime t, DateTime now)
        {
            CultureInfo ci = CultureInfo.InvariantCulture;
            if (t.Date == now.Date) return "сегодня в " + t.ToString("HH:mm", ci);
            if (t.Date == now.Date.AddDays(-1)) return "вчера в " + t.ToString("HH:mm", ci);
            if (t.Year == now.Year) return t.ToString("dd.MM 'в' HH:mm", ci);
            return t.ToString("dd.MM.yyyy 'в' HH:mm", ci);
        }
    }

    // ---- Ярлыки .lnk через IShellLinkW (в отличие от WScript.Shell, полностью поддерживает Unicode в путях) ----

    public class ShortcutInfo
    {
        public string TargetPath = "";
        public string Arguments = "";
        public string WorkingDirectory = "";
        public string Description = "";
        public string IconLocation = "";
        public int IconIndex;
        public int ShowCmd = 1;
    }

    [ComImport, Guid("00021401-0000-0000-C000-000000000046")]
    internal class CShellLink { }

    [ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("000214F9-0000-0000-C000-000000000046")]
    internal interface IShellLinkW
    {
        void GetPath([Out, MarshalAs(UnmanagedType.LPWStr)] System.Text.StringBuilder pszFile, int cch, IntPtr pfd, uint fFlags);
        void GetIDList(out IntPtr ppidl);
        void SetIDList(IntPtr pidl);
        void GetDescription([Out, MarshalAs(UnmanagedType.LPWStr)] System.Text.StringBuilder pszName, int cch);
        void SetDescription([MarshalAs(UnmanagedType.LPWStr)] string pszName);
        void GetWorkingDirectory([Out, MarshalAs(UnmanagedType.LPWStr)] System.Text.StringBuilder pszDir, int cch);
        void SetWorkingDirectory([MarshalAs(UnmanagedType.LPWStr)] string pszDir);
        void GetArguments([Out, MarshalAs(UnmanagedType.LPWStr)] System.Text.StringBuilder pszArgs, int cch);
        void SetArguments([MarshalAs(UnmanagedType.LPWStr)] string pszArgs);
        void GetHotkey(out short pwHotkey);
        void SetHotkey(short wHotkey);
        void GetShowCmd(out int piShowCmd);
        void SetShowCmd(int iShowCmd);
        void GetIconLocation([Out, MarshalAs(UnmanagedType.LPWStr)] System.Text.StringBuilder pszIconPath, int cch, out int piIcon);
        void SetIconLocation([MarshalAs(UnmanagedType.LPWStr)] string pszIconPath, int iIcon);
        void SetRelativePath([MarshalAs(UnmanagedType.LPWStr)] string pszPathRel, int dwReserved);
        void Resolve(IntPtr hwnd, uint fFlags);
        void SetPath([MarshalAs(UnmanagedType.LPWStr)] string pszFile);
    }

    public static class Shortcut
    {
        public static ShortcutInfo Read(string path)
        {
            object link = new CShellLink();
            try
            {
                ((System.Runtime.InteropServices.ComTypes.IPersistFile)link).Load(path, 0);
                IShellLinkW sl = (IShellLinkW)link;
                ShortcutInfo info = new ShortcutInfo();
                System.Text.StringBuilder sb = new System.Text.StringBuilder(4096);
                try { sl.GetPath(sb, sb.Capacity, IntPtr.Zero, 0); info.TargetPath = sb.ToString(); } catch { }
                sb = new System.Text.StringBuilder(8192);
                sl.GetArguments(sb, sb.Capacity); info.Arguments = sb.ToString();
                sb = new System.Text.StringBuilder(4096);
                sl.GetWorkingDirectory(sb, sb.Capacity); info.WorkingDirectory = sb.ToString();
                sb = new System.Text.StringBuilder(4096);
                try { sl.GetDescription(sb, sb.Capacity); info.Description = sb.ToString(); } catch { }
                sb = new System.Text.StringBuilder(4096);
                int idx;
                try { sl.GetIconLocation(sb, sb.Capacity, out idx); info.IconLocation = sb.ToString(); info.IconIndex = idx; } catch { }
                int show;
                sl.GetShowCmd(out show); info.ShowCmd = show;
                return info;
            }
            finally { Marshal.FinalReleaseComObject(link); }
        }

        public static void Write(string path, ShortcutInfo info)
        {
            object link = new CShellLink();
            try
            {
                IShellLinkW sl = (IShellLinkW)link;
                sl.SetPath(info.TargetPath ?? "");
                sl.SetArguments(info.Arguments ?? "");
                if (!string.IsNullOrEmpty(info.WorkingDirectory)) sl.SetWorkingDirectory(info.WorkingDirectory);
                if (!string.IsNullOrEmpty(info.Description)) sl.SetDescription(info.Description);
                if (!string.IsNullOrEmpty(info.IconLocation)) sl.SetIconLocation(info.IconLocation, info.IconIndex);
                sl.SetShowCmd(info.ShowCmd == 0 ? 1 : info.ShowCmd);
                ((System.Runtime.InteropServices.ComTypes.IPersistFile)link).Save(path, true);
            }
            finally { Marshal.FinalReleaseComObject(link); }
        }
    }

    public static class Native
    {
        [DllImport("dwmapi.dll")]
        private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);

        /// <summary>Тёмный заголовок окна (Windows 10 20H1+ / 11). Ошибки игнорируются.</summary>
        public static void UseDarkTitleBar(IntPtr hwnd)
        {
            try
            {
                int on = 1;
                if (DwmSetWindowAttribute(hwnd, 20, ref on, 4) != 0)
                    DwmSetWindowAttribute(hwnd, 19, ref on, 4);
            }
            catch { }
        }
    }
}
'@
}

#endregion

#region Конфигурация

$script:EditableFields = @('Name', 'Group', 'ScriptPath', 'Executable', 'Arguments', 'WorkingDirectory', 'WindowStyle', 'RunAsAdmin', 'Description')
$script:LogPath = $null

function Get-DashboardConfigPath {
    <# Где хранится config.json: переменная SCRIPTSDASHBOARD_CONFIG > config.json рядом с программой (портативный режим) > %APPDATA%. #>
    param([string]$AppRoot)
    if ($env:SCRIPTSDASHBOARD_CONFIG) { return $env:SCRIPTSDASHBOARD_CONFIG }
    if ($AppRoot) {
        $portable = Join-Path $AppRoot 'config.json'
        if (Test-Path -LiteralPath $portable -PathType Leaf) { return $portable }
    }
    Join-Path ([Environment]::GetFolderPath('ApplicationData')) 'ScriptsDashboard\config.json'
}

function Get-DashboardDefaultSettings {
    [pscustomobject]@{
        CloseToTray             = $true
        Topmost                 = $false
        NotifyOnExit            = $true
        DefaultExecutable       = 'powershell.exe'
        DefaultArguments        = '-NoProfile -ExecutionPolicy Bypass -File "{script}"'
        DefaultWorkingDirectory = '{dir}'
        LastFolder              = ''
        WindowLeft              = $null
        WindowTop               = $null
        WindowWidth             = $null
        WindowHeight            = $null
    }
}

function ConvertTo-ScriptEntry {
    <# PSCustomObject из JSON -> ScriptsDashboard.ScriptEntry #>
    param([Parameter(Mandatory)]$InputObject)
    $e = New-Object ScriptsDashboard.ScriptEntry
    foreach ($n in @('Id') + $script:EditableFields + @('Order')) {
        $p = $InputObject.PSObject.Properties[$n]
        if ($p -and $null -ne $p.Value) { $e.$n = $p.Value }
    }
    $p = $InputObject.PSObject.Properties['LastRun']
    if ($p -and $p.Value) {
        $v = $p.Value
        try {
            if ($v -isnot [datetime]) {
                $v = [datetime]::Parse([string]$v, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind)
            }
            if ($v.Kind -eq [DateTimeKind]::Utc) { $v = $v.ToLocalTime() }
            $e.LastRun = $v
        } catch { }
    }
    $p = $InputObject.PSObject.Properties['LastExitCode']
    if ($p -and $null -ne $p.Value) { $e.LastExitCode = [int]$p.Value }
    $e
}

function ConvertFrom-ScriptEntry {
    <# ScriptEntry -> упорядоченный PSCustomObject для JSON #>
    param([Parameter(Mandatory)][ScriptsDashboard.ScriptEntry]$Entry)
    $lastRun = $null
    if ($null -ne $Entry.LastRun) {
        $lastRun = ([datetime]$Entry.LastRun).ToString('o', [Globalization.CultureInfo]::InvariantCulture)
    }
    [pscustomobject]@{
        Id               = $Entry.Id
        Name             = $Entry.Name
        Group            = $Entry.Group
        ScriptPath       = $Entry.ScriptPath
        Executable       = $Entry.Executable
        Arguments        = $Entry.Arguments
        WorkingDirectory = $Entry.WorkingDirectory
        WindowStyle      = $Entry.WindowStyle
        RunAsAdmin       = $Entry.RunAsAdmin
        Description      = $Entry.Description
        Order            = $Entry.Order
        LastRun          = $lastRun
        LastExitCode     = $Entry.LastExitCode
    }
}

function Import-DashboardConfig {
    <# Читает конфиг. Возвращает объект { Path; Settings; Scripts (List[ScriptEntry]); Warning } #>
    param([Parameter(Mandatory)][string]$Path)
    $script:LogPath = Join-Path (Split-Path -Parent $Path) 'dashboard.log'
    $settings = Get-DashboardDefaultSettings
    $entries = New-Object 'System.Collections.Generic.List[ScriptsDashboard.ScriptEntry]'
    $warning = $null

    if (Test-Path -LiteralPath $Path -PathType Leaf) {
        $raw = [IO.File]::ReadAllText($Path)
        if ($raw.Trim()) {
            $data = $null
            try { $data = $raw | ConvertFrom-Json }
            catch {
                $broken = '{0}.broken-{1:yyyyMMdd-HHmmss}' -f $Path, (Get-Date)
                Copy-Item -LiteralPath $Path -Destination $broken -Force
                $warning = "Файл настроек повреждён и сохранён как $broken. Начинаем с пустого списка."
                Write-DashboardLog $warning
            }
            if ($data) {
                if ($data.PSObject.Properties['Settings'] -and $data.Settings) {
                    foreach ($p in $data.Settings.PSObject.Properties) {
                        if ($settings.PSObject.Properties[$p.Name]) { $settings.($p.Name) = $p.Value }
                    }
                }
                if ($data.PSObject.Properties['Scripts']) {
                    foreach ($s in @($data.Scripts)) {
                        if ($null -ne $s) { $entries.Add((ConvertTo-ScriptEntry $s)) }
                    }
                }
            }
        }
    }
    [pscustomobject]@{ Path = $Path; Settings = $settings; Scripts = $entries; Warning = $warning }
}

function Export-DashboardConfig {
    <# Атомарно сохраняет конфиг (через временный файл, с резервной копией .bak). #>
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)]$Settings,
        [AllowEmptyCollection()][object[]]$Scripts = @()
    )
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }

    $list = New-Object System.Collections.Generic.List[object]
    foreach ($s in $Scripts) { if ($null -ne $s) { $list.Add((ConvertFrom-ScriptEntry $s)) } }
    $payload = [pscustomobject]@{
        Version  = 1
        Settings = $Settings
        Scripts  = $list.ToArray()
    }
    $json = ConvertTo-Json -InputObject $payload -Depth 6
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    $tmp = "$Path.tmp"
    [IO.File]::WriteAllText($tmp, $json, $utf8)
    if (Test-Path -LiteralPath $Path) {
        [IO.File]::Replace($tmp, $Path, "$Path.bak")
    } else {
        [IO.File]::Move($tmp, $Path)
    }
}

function Write-DashboardLog {
    param([string]$Message)
    try {
        if (-not $script:LogPath) { return }
        $dir = Split-Path -Parent $script:LogPath
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        # Не даём логу разрастаться бесконечно
        if ((Test-Path -LiteralPath $script:LogPath) -and (Get-Item -LiteralPath $script:LogPath).Length -gt 1MB) {
            Move-Item -LiteralPath $script:LogPath -Destination "$($script:LogPath).old" -Force
        }
        $line = '{0:yyyy-MM-dd HH:mm:ss}  {1}{2}' -f (Get-Date), $Message, [Environment]::NewLine
        [IO.File]::AppendAllText($script:LogPath, $line, (New-Object System.Text.UTF8Encoding($false)))
    } catch { }
}

#endregion

#region Записи

function New-ScriptEntry {
    <# Новая запись для файла с настройками запуска по умолчанию (зависят от расширения). #>
    param([string]$Path, $Settings)
    if (-not $Settings) { $Settings = Get-DashboardDefaultSettings }
    $e = New-Object ScriptsDashboard.ScriptEntry
    $ext = ''
    if ($Path) {
        $full = [IO.Path]::GetFullPath([Environment]::ExpandEnvironmentVariables($Path.Trim().Trim('"')))
        $e.ScriptPath = $full
        $e.Name = [IO.Path]::GetFileNameWithoutExtension($full)
        $ext = [IO.Path]::GetExtension($full).ToLowerInvariant()
    } else {
        $e.Name = 'Новая команда'
    }

    if (-not $Path) {
        $e.Executable = $Settings.DefaultExecutable
        $e.Arguments = '-NoProfile -NoExit -Command "Write-Host Привет"'
        $e.WorkingDirectory = '%USERPROFILE%'
    } elseif ($ext -eq '.ps1') {
        $e.Executable = $Settings.DefaultExecutable
        $e.Arguments = $Settings.DefaultArguments
        $e.WorkingDirectory = $Settings.DefaultWorkingDirectory
    } else {
        # .bat, .cmd, .exe, .py и т.д. — открываем «как двойным щелчком»
        $e.Executable = '{script}'
        $e.Arguments = ''
        $e.WorkingDirectory = '{dir}'
    }
    $e
}

function Copy-ScriptEntry {
    param([Parameter(Mandatory)][ScriptsDashboard.ScriptEntry]$Entry, [switch]$KeepId)
    $c = New-Object ScriptsDashboard.ScriptEntry
    Copy-ScriptEntryFields -Source $Entry -Target $c
    $c.Order = $Entry.Order
    if ($KeepId) { $c.Id = $Entry.Id }
    $c
}

function Copy-ScriptEntryFields {
    <# Копирует только редактируемые поля (без статистики запусков). #>
    param([Parameter(Mandatory)]$Source, [Parameter(Mandatory)]$Target)
    foreach ($n in $script:EditableFields) { $Target.$n = $Source.$n }
}

function Test-DuplicateEntry {
    param([Parameter(Mandatory)]$Entry, [object[]]$Existing)
    foreach ($x in $Existing) {
        if ($null -eq $x -or [object]::ReferenceEquals($x, $Entry)) { continue }
        if ($x.ExpandedScriptPath -ieq $Entry.ExpandedScriptPath -and
            $x.Executable -ieq $Entry.Executable -and
            $x.Arguments -ieq $Entry.Arguments) { return $true }
    }
    $false
}

function Test-EntryMatchesFilter {
    <# Поиск: все слова запроса должны встречаться в названии, группе, пути или описании. #>
    param($Entry, [string]$Filter)
    if ([string]::IsNullOrWhiteSpace($Filter)) { return $true }
    $hay = '{0} {1} {2} {3}' -f $Entry.Name, $Entry.Group, $Entry.ScriptPath, $Entry.Description
    foreach ($word in ($Filter -split '\s+')) {
        if ($word -and $hay.IndexOf($word, [StringComparison]::OrdinalIgnoreCase) -lt 0) { return $false }
    }
    $true
}

function Resolve-DroppedPaths {
    <# Файлы — как есть; из папок берутся *.ps1 (без вложенных папок). #>
    param([string[]]$Paths)
    foreach ($p in $Paths) {
        if (-not $p) { continue }
        if (Test-Path -LiteralPath $p -PathType Container) {
            Get-ChildItem -LiteralPath $p -File -Filter '*.ps1' | Sort-Object Name | ForEach-Object { $_.FullName }
        } elseif (Test-Path -LiteralPath $p -PathType Leaf) {
            $p
        }
    }
}

#endregion

#region Строка запуска

$script:PsSwitches = @{
    NoExit    = @{ Detect = '(?i)(?<=^|\s)-NoExit(?=\s|$)';                                  Token = '-NoExit' }
    NoProfile = @{ Detect = '(?i)(?<=^|\s)-(?:NoProfile|nop)(?=\s|$)';                       Token = '-NoProfile' }
    Bypass    = @{ Detect = '(?i)(?<=^|\s)-(?:ExecutionPolicy|ep|ex)\s+Bypass(?=\s|$)'
                   Any    = '(?i)(?<=^|\s)-(?:ExecutionPolicy|ep|ex)\s+\S+';                 Token = '-ExecutionPolicy Bypass' }
}

function Test-IsPowerShellHost {
    param([string]$Executable)
    if ([string]::IsNullOrWhiteSpace($Executable)) { return $false }
    try { $leaf = [IO.Path]::GetFileName($Executable.Trim().Trim('"')).ToLowerInvariant() } catch { return $false }
    $leaf -in @('powershell.exe', 'powershell', 'pwsh.exe', 'pwsh')
}

function Split-PsArguments {
    <# Делит аргументы powershell.exe на «ключи хоста» и всё, начиная с -File/-Command (это уже аргументы скрипта). #>
    param([string]$Arguments)
    if ($null -eq $Arguments) { $Arguments = '' }
    $m = [regex]::Match($Arguments, '(?i)(?<=^|\s)-(?:File|f|Command|c|EncodedCommand|ec|e)(?=\s|$)')
    if ($m.Success) { , @($Arguments.Substring(0, $m.Index), $Arguments.Substring($m.Index)) }
    else { , @($Arguments, '') }
}

function Test-ArgumentSwitch {
    param([string]$Arguments, [Parameter(Mandatory)][ValidateSet('NoExit', 'NoProfile', 'Bypass')][string]$Switch)
    $prefix = (Split-PsArguments $Arguments)[0]
    [regex]::IsMatch($prefix, $script:PsSwitches[$Switch].Detect)
}

function Set-ArgumentSwitch {
    <# Включает/выключает ключ PowerShell в строке аргументов, не трогая часть после -File/-Command. #>
    param(
        [string]$Arguments,
        [Parameter(Mandatory)][ValidateSet('NoExit', 'NoProfile', 'Bypass')][string]$Switch,
        [Parameter(Mandatory)][bool]$Enabled
    )
    $parts = Split-PsArguments $Arguments
    $prefix = $parts[0]; $rest = $parts[1]
    $def = $script:PsSwitches[$Switch]
    $pattern = $def.Detect
    if ($def.ContainsKey('Any')) { $pattern = $def.Any }
    $prefix = [regex]::Replace($prefix, $pattern, '')
    if ($Enabled) { $prefix = $def.Token + ' ' + $prefix }
    $prefix = ($prefix -replace '\s+', ' ').Trim()
    $rest = $rest.Trim()
    if ($prefix -and $rest) { return "$prefix $rest" }
    return "$prefix$rest"
}

function Resolve-EntryScriptPath {
    param($Entry)
    $p = [string]$Entry.ScriptPath
    $p = $p.Trim().Trim('"')
    if (-not $p) { return '' }
    $p = [Environment]::ExpandEnvironmentVariables($p)
    try { return [IO.Path]::GetFullPath($p) } catch { return $p }
}

function Expand-EntryTemplate {
    <# Подставляет {script} {dir} {name} {file} и %ПЕРЕМЕННЫЕ% среды. #>
    param([string]$Text, $Entry)
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $path = Resolve-EntryScriptPath $Entry
    $map = [ordered]@{ script = $path; dir = ''; name = ''; file = '' }
    if ($path) {
        $map.dir = [IO.Path]::GetDirectoryName($path)
        $map.name = [IO.Path]::GetFileNameWithoutExtension($path)
        $map.file = [IO.Path]::GetFileName($path)
    }
    $out = $Text
    foreach ($k in @($map.Keys)) {
        $value = [string]$map[$k]
        $out = [regex]::Replace($out, '(?i)\{' + $k + '\}', $value.Replace('$', '$$'))
    }
    [Environment]::ExpandEnvironmentVariables($out)
}

function Format-CommandLine {
    param([string]$FileName, [string]$Arguments)
    $exe = $FileName
    if ($exe -match '\s' -and $exe -notmatch '^".*"$') { $exe = '"' + $exe + '"' }
    if ($Arguments) { return "$exe $Arguments" }
    $exe
}

function Get-EntryLaunchInfo {
    <# Что именно будет запущено: программа, аргументы, папка, стиль окна, verb (runas). #>
    param([Parameter(Mandatory)]$Entry, [string]$ExtraArguments, [switch]$AsAdmin)

    $script = Resolve-EntryScriptPath $Entry
    $exe = (Expand-EntryTemplate $Entry.Executable $Entry).Trim()
    if (-not $exe) {
        if ($script -and [IO.Path]::GetExtension($script) -ieq '.ps1') { $exe = 'powershell.exe' } else { $exe = $script }
    }
    $arguments = (Expand-EntryTemplate $Entry.Arguments $Entry).Trim()

    $style = [ScriptsDashboard.ScriptEntry]::NormalizeWindowStyle($Entry.WindowStyle)
    # Для PowerShell скрытое окно надёжнее задать ещё и ключом (иначе консоль может мелькнуть / открыться в Терминале)
    if ($style -eq 'Hidden' -and (Test-IsPowerShellHost $exe)) {
        $prefix = (Split-PsArguments $arguments)[0]
        if ($prefix -notmatch '(?i)(?<=^|\s)-w\w*\s') {   # -WindowStyle и его сокращения (-w, -win …)
            $arguments = ('-WindowStyle Hidden ' + $arguments).Trim()
        }
    }
    if ($ExtraArguments) { $arguments = ($arguments + ' ' + $ExtraArguments.Trim()).Trim() }

    $wd = (Expand-EntryTemplate $Entry.WorkingDirectory $Entry).Trim().Trim('"')
    if (-not $wd -or -not (Test-Path -LiteralPath $wd -PathType Container)) {
        $wd = ''
        if ($script) {
            $sd = [IO.Path]::GetDirectoryName($script)
            if ($sd -and (Test-Path -LiteralPath $sd -PathType Container)) { $wd = $sd }
        }
        if (-not $wd) { $wd = [Environment]::GetFolderPath('UserProfile') }
    }

    $verb = ''
    if ($Entry.RunAsAdmin -or $AsAdmin) { $verb = 'runas' }

    # При повышении прав Windows часто игнорирует рабочую папку (процесс стартует в System32).
    # У PowerShell 7 есть ключ -WorkingDirectory — подставляем его сами, если пользователь не указал.
    if ($verb -and (Test-IsPowerShellHost $exe) -and ([IO.Path]::GetFileNameWithoutExtension($exe.Trim('"')) -ieq 'pwsh')) {
        $prefix = (Split-PsArguments $arguments)[0]
        if ($prefix -notmatch '(?i)(?<=^|\s)-(?:WorkingDirectory|wd)\s') {
            # Обратный слэш перед закрывающей кавычкой экранирует её, поэтому хвостовой \ убираем;
            # для корня диска ("C:\") удваиваем его: "C:\\" разбирается как C:\
            $wdArg = $wd.TrimEnd('\')
            if ($wdArg -match '^[A-Za-z]:$') { $wdArg += '\\' }
            $arguments = ('-WorkingDirectory "{0}" {1}' -f $wdArg, $arguments).Trim()
        }
    }

    [pscustomobject]@{
        FileName         = $exe
        Arguments        = $arguments
        WorkingDirectory = $wd
        WindowStyle      = [System.Diagnostics.ProcessWindowStyle]$style
        Verb             = $verb
        CommandLine      = Format-CommandLine $exe $arguments
    }
}

function Start-ScriptEntry {
    <# Запускает запись. Возвращает Process (или $null, если ОС не создала новый процесс). #>
    param([Parameter(Mandatory)]$Entry, [string]$ExtraArguments, [switch]$AsAdmin)
    $info = Get-EntryLaunchInfo -Entry $Entry -ExtraArguments $ExtraArguments -AsAdmin:$AsAdmin
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $info.FileName.Trim('"')
    $psi.Arguments = $info.Arguments
    $psi.WorkingDirectory = $info.WorkingDirectory
    $psi.UseShellExecute = $true
    $psi.WindowStyle = $info.WindowStyle
    if ($info.Verb) { $psi.Verb = $info.Verb }
    [System.Diagnostics.Process]::Start($psi)
}

function Test-UserCancelledError {
    <# true, если запуск отменён в окне UAC (Win32 ошибка 1223). #>
    param($ErrorRecord)
    $ex = $ErrorRecord
    if ($ErrorRecord -is [System.Management.Automation.ErrorRecord]) { $ex = $ErrorRecord.Exception }
    while ($ex) {
        if ($ex -is [System.ComponentModel.Win32Exception] -and $ex.NativeErrorCode -eq 1223) { return $true }
        $ex = $ex.InnerException
    }
    $false
}

#endregion

#region Ярлыки (.lnk)

function Find-ScriptPathInArguments {
    <# Ищет путь к скрипту в аргументах powershell.exe. Возвращает { Path; Index; Length } или $null. #>
    param([string]$Arguments)
    if (-not $Arguments) { return $null }
    $patterns = @(
        '(?i)(?:^|\s)-f(?:ile)?\s+"(?<p>[^"]+)"',
        "(?i)(?:^|\s)-f(?:ile)?\s+'(?<p>[^']+)'",
        '(?i)(?:^|\s)-f(?:ile)?\s+(?<p>[^\s"'']+)',
        '(?i)"\s*(?<p>[^"&]+?\.ps1)\s*"',
        "(?i)'(?<p>[^']+?\.ps1)'",
        '(?i)(?<p>[^\s"''&]+\.ps1)(?=\s|$|")'
    )
    foreach ($pat in $patterns) {
        $m = [regex]::Match($Arguments, $pat)
        if ($m.Success) {
            $g = $m.Groups['p']
            return [pscustomobject]@{ Path = $g.Value; Index = $g.Index; Length = $g.Length }
        }
    }
    $null
}

function Test-ShortcutRunAsAdmin {
    <# Флаг «Запуск от имени администратора» хранится в LinkFlags (бит 0x2000) по смещению 0x14. #>
    param([Parameter(Mandatory)][string]$Path)
    try {
        $bytes = [IO.File]::ReadAllBytes($Path)
        if ($bytes.Length -lt 0x18 -or $bytes[0] -ne 0x4C) { return $false }
        $flags = [BitConverter]::ToUInt32($bytes, 0x14)
        return (($flags -band 0x2000) -ne 0)
    } catch { return $false }
}

function Import-ShortcutFile {
    <# Превращает ярлык .lnk в запись. Для ярлыков на powershell.exe вытаскивает путь к скрипту и заменяет его на {script}. #>
    param([Parameter(Mandatory)][string]$Path, $Settings)
    if (-not $Settings) { $Settings = Get-DashboardDefaultSettings }
    $full = [IO.Path]::GetFullPath($Path)
    $lnk = [ScriptsDashboard.Shortcut]::Read($full)
    $target = [string]$lnk.TargetPath
    $arguments = [string]$lnk.Arguments
    $wd = [string]$lnk.WorkingDirectory
    if (-not $target) { throw "У ярлыка нет пути к программе (возможно, это ярлык на объект оболочки или сайт): $Path" }

    $e = New-Object ScriptsDashboard.ScriptEntry
    $e.Name = [IO.Path]::GetFileNameWithoutExtension($full)
    $e.Description = [string]$lnk.Description
    $e.RunAsAdmin = Test-ShortcutRunAsAdmin $full
    # SW_SHOWMAXIMIZED = 3; SW_SHOWMINIMIZED = 2, SW_SHOWMINNOACTIVE = 7
    switch ([int]$lnk.ShowCmd) { 3 { $e.WindowStyle = 'Maximized' } 2 { $e.WindowStyle = 'Minimized' } 7 { $e.WindowStyle = 'Minimized' } default { $e.WindowStyle = 'Normal' } }

    if (Test-IsPowerShellHost $target) {
        $e.Executable = [IO.Path]::GetFileName($target)
        $found = Find-ScriptPathInArguments $arguments
        if ($found) {
            $sp = [Environment]::ExpandEnvironmentVariables($found.Path)
            if (-not [IO.Path]::IsPathRooted($sp) -and $wd) { $sp = Join-Path ([Environment]::ExpandEnvironmentVariables($wd)) $sp }
            $e.ScriptPath = $sp
            $e.Arguments = $arguments.Substring(0, $found.Index) + '{script}' + $arguments.Substring($found.Index + $found.Length)
        } else {
            $e.Arguments = $arguments
        }
        if ($arguments -match '(?i)(?<=^|\s)-(?:WindowStyle|w)\s+Hidden(?=\s|$)') { $e.WindowStyle = 'Hidden' }
    } elseif ([IO.Path]::GetExtension($target) -ieq '.ps1') {
        $e.ScriptPath = $target
        $e.Executable = $Settings.DefaultExecutable
        $e.Arguments = $Settings.DefaultArguments
    } else {
        $e.ScriptPath = $target
        $e.Executable = '{script}'
        $e.Arguments = $arguments
    }

    # Рабочая папка: если совпадает с папкой скрипта — храним как {dir}
    $scriptDir = ''
    if ($e.ScriptPath) { $scriptDir = [IO.Path]::GetDirectoryName($e.ExpandedScriptPath) }
    if (-not $wd -or ($scriptDir -and ($wd.TrimEnd('\') -ieq $scriptDir.TrimEnd('\')))) { $e.WorkingDirectory = '{dir}' }
    else { $e.WorkingDirectory = $wd }
    $e
}

function New-WindowsShortcut {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$TargetPath,
        [string]$Arguments = '',
        [string]$WorkingDirectory = '',
        [string]$IconLocation = '',
        [string]$Description = ''
    )
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $info = New-Object ScriptsDashboard.ShortcutInfo
    $info.TargetPath = $TargetPath
    $info.Arguments = $Arguments
    $info.WorkingDirectory = $WorkingDirectory
    $info.Description = $Description
    if ($IconLocation) {
        # формат "путь,индекс"
        $m = [regex]::Match($IconLocation, '^(?<p>.*?)(?:,(?<i>-?\d+))?$')
        $info.IconLocation = $m.Groups['p'].Value
        if ($m.Groups['i'].Success) { $info.IconIndex = [int]$m.Groups['i'].Value }
    }
    [ScriptsDashboard.Shortcut]::Write([IO.Path]::GetFullPath($Path), $info)
}

function Remove-ToRecycleBin {
    param([Parameter(Mandatory)][string]$Path)
    Add-Type -AssemblyName Microsoft.VisualBasic
    [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile(
        $Path,
        [Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs,
        [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin)
}

#endregion

#region Запуск самой панели / автозагрузка

function Get-DashboardLauncher {
    <# Как запускать панель без окна консоли: wscript.exe + Start-Dashboard.vbs #>
    param([Parameter(Mandatory)][string]$AppRoot)
    [pscustomobject]@{
        TargetPath   = Join-Path $env:WINDIR 'System32\wscript.exe'
        Arguments    = '"' + (Join-Path $AppRoot 'Start-Dashboard.vbs') + '"'
        IconLocation = (Join-Path $AppRoot 'assets\app.ico') + ',0'
    }
}

function Get-DashboardAutoStartPath {
    Join-Path ([Environment]::GetFolderPath('Startup')) 'Scripts Dashboard.lnk'
}

function Test-DashboardAutoStart {
    Test-Path -LiteralPath (Get-DashboardAutoStartPath)
}

function Set-DashboardAutoStart {
    param([Parameter(Mandatory)][bool]$Enabled, [Parameter(Mandatory)][string]$AppRoot)
    $lnk = Get-DashboardAutoStartPath
    if ($Enabled) {
        $l = Get-DashboardLauncher -AppRoot $AppRoot
        New-WindowsShortcut -Path $lnk -TargetPath $l.TargetPath -Arguments ($l.Arguments + ' -Minimized') `
            -WorkingDirectory $AppRoot -IconLocation $l.IconLocation -Description 'Scripts Dashboard (в трее)'
    } elseif (Test-Path -LiteralPath $lnk) {
        Remove-Item -LiteralPath $lnk -Force
    }
}

#endregion

Export-ModuleMember -Function *
