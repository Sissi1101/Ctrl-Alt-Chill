param([switch]$Test, [switch]$Settings, [switch]$Background, [string]$PortableExe)
# =====================================================================
#  MY Reminder v8.2.4 —— 久坐休息提醒
#  - 双击便携程序打开毛玻璃设置；启动提醒后收起到托盘
#  - 开会可推迟（次数不限）或跳过本次；全程静音
#  - 休息界面可切换动作，点击按钮或按 Esc 提前结束
#  - 双击托盘里的 MY 鱼形图标打开设置窗口
#  - 所有设置都在设置窗口里改，保存在同文件夹的 config.json
# =====================================================================

$script:AppName  = 'MY Reminder'
$script:Version  = 'v8.2.4'
$script:TestMode = [bool]$Test

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$script:PortableExe = $PortableExe
$AppDir = if ($script:PortableExe) { Split-Path -LiteralPath $script:PortableExe } else { $PSScriptRoot }
$script:UiDir = Join-Path $AppDir 'ui'
$script:ConfigPath = Join-Path $AppDir 'config.json'
$script:LogPath    = Join-Path $AppDir 'ctrlaltchill.log'
$script:WallDir    = Join-Path $AppDir 'wallpapers'
$script:VideoDir   = Join-Path $AppDir 'videos'
$startupFolder = [Environment]::GetFolderPath('Startup')
$script:StartupLnk = Join-Path $startupFolder ($script:AppName + '.lnk')
$script:LegacyStartupLnk = Join-Path $startupFolder 'Ctrl-Alt-Chill.lnk'

function Write-Log([string]$msg) {
    try { Add-Content -LiteralPath $script:LogPath -Value ("{0}  {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $msg) -Encoding UTF8 -ErrorAction Stop } catch { }
}

# ---------- 只允许运行一个实例 ----------
$createdNew = $false
$script:Mutex = New-Object System.Threading.Mutex($true, 'Local\CtrlAltChill', [ref]$createdNew)
if (-not $createdNew) {
    if (-not $Background) {
        try {
            $wake = [System.Threading.EventWaitHandle]::OpenExisting('Local\CtrlAltChill.OpenSettings')
            try { [void]$wake.Set() } finally { $wake.Dispose() }
        } catch {
            [System.Windows.Forms.MessageBox]::Show("$($script:AppName) 正在运行。请双击托盘里的 MY 鱼形图标打开设置。", $script:AppName) | Out-Null
        }
    }
    $script:Mutex.Dispose()
    return
}
$script:SettingsSignal = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::AutoReset, 'Local\CtrlAltChill.OpenSettings')

# ---------- 系统接口：空闲检测 / DPI / 毛玻璃 / 共享屏幕隐藏 ----------
$script:NativeOk = $true
try {
    if (-not ('CtrlAltChill.Desktop' -as [type])) {
        $refs = @([System.Windows.Interop.HwndSource].Assembly.Location, [System.Windows.DependencyObject].Assembly.Location)
        Add-Type -Path (Join-Path $AppDir 'native\Desktop.cs') -ReferencedAssemblies $refs -ErrorAction Stop
    }
    if (-not $script:PortableExe) { [void][CtrlAltChill.Desktop]::SetProcessDPIAware() }
} catch { $script:NativeOk = $false; Write-Log ('系统接口加载失败: ' + $_.Exception.Message) }

try {
    if (-not ('CtrlAltChill.OnlineQuotes' -as [type])) {
        $quoteRefs = @('System.dll', 'System.Core.dll', 'System.Net.Http.dll', 'System.Runtime.Serialization.dll', 'System.Xml.dll')
        Add-Type -Path (Join-Path $AppDir 'native\OnlineQuotes.cs') -ReferencedAssemblies $quoteRefs -ErrorAction Stop
    }
} catch { Write-Log ('联网语录加载失败: ' + $_.Exception.Message) }
$script:OnlineQuotesAvailable = [bool]('CtrlAltChill.OnlineQuotes' -as [type])
try {
    if (-not ('CtrlAltChill.OnlineTips' -as [type])) {
        $tipRefs = @('System.dll', 'System.Core.dll', 'System.Net.Http.dll')
        Add-Type -Path (Join-Path $AppDir 'native\OnlineTips.cs') -ReferencedAssemblies $tipRefs -ErrorAction Stop
    }
} catch { Write-Log ('联网放松指引加载失败: ' + $_.Exception.Message) }
$script:OnlineTipsAvailable = [bool]('CtrlAltChill.OnlineTips' -as [type])
$script:LastOnlineTip = ''
$script:CameraAvailable = $false
if ('CtrlAltChill.StandCamera' -as [type]) {
    try { $script:CameraAvailable = [CtrlAltChill.StandCamera]::IsSupported } catch { }
}

function Get-IdleSeconds {
    if (-not $script:NativeOk) { return 0 }
    try { return [CtrlAltChill.Desktop]::IdleSeconds() } catch { return 0 }
}

# ---------- 默认设置 ----------
$script:DefaultQuotes = @(
    '肩膀先下班五分钟。',
    '这几分钟归你，去接杯水吧。',
    '把鼠标交给桌面，把目光借给窗外。',
    '趁茶还温，喝一口再回来。',
    '给自己留一趟从工位到饮水机的散步。',
    '消息先放一放，轮到自己歇一会儿了。',
    '站起来晃晃，顺手给杯子续点水。',
    '让屏幕亮着，你去看看窗外的光。',
    '今天已经忙了挺久，歇一会儿吧。',
    '下一个待办，给自己倒杯水。',
    '抬头看看远处，给眼睛换个风景。',
    '走廊这一小段路，可以慢慢走。',
    '杯子该续水了，人也该透透气。',
    '放开鼠标，松一松握了一上午的手。',
    '先站起来伸个懒腰，等会儿接着做。',
    '刚好有空，给自己泡杯茶。',
    '茶水间见。今天这杯水慢慢喝。',
    '椅子替你守着工位，你去转一圈。'
)
$script:DefaultTips = @(
    '站起来，双脚与肩同宽，慢慢做几次深呼吸。',
    '肩膀向后、向下缓慢绕圈 10 次，放松肩颈。',
    '头缓慢向左侧倾，停 10 秒；再换右侧。动作要轻柔。',
    '双手叉腰，身体缓慢向左、向右转动，放松腰背。',
    '双手向上伸直，整个人向上拉伸，保持 10 秒。',
    '双手在背后交握，挺胸，肩胛骨向中间夹紧，保持 10 秒。',
    '踮起脚尖再放下，重复 15 次，促进腿部血液循环。',
    '看向窗外远处 20 秒，让眼睛也休息一下。',
    '去接杯水，走动一下。'
)

function New-DefaultConfig {
    return [ordered]@{
        WorkStart            = '09:00'
        WorkEnd              = '18:00'
        IntervalMinutes      = 60
        LunchEnabled         = $true
        LunchStart           = '11:30'
        LunchEnd             = '13:00'
        WorkDays             = @(1, 2, 3, 4, 5)
        BreakMinutes         = 5
        WarnSeconds          = 60
        IdleSkipMinutes      = 5
        HideWhenSharing      = $true
        UseWindowsWallpapers = $true
        VideoMuted           = $true
        UseOnlineQuotes      = $true
        UseOnlineTips        = $true
        VerifyStanding       = $true
        StandMode            = 'Desk'
        Quotes               = $script:DefaultQuotes
        Tips                 = $script:DefaultTips
    }
}

function Test-OldDefaultQuotes([object[]]$quotes) {
    if ($quotes.Count -ne 22) { return $false }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes(($quotes -join "`n"))
        $digest = [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-', '')
        # Only migrate the exact packaged v8 quote list. Keep edited lists as supplied.
        return $digest -eq 'E909DB6FD1BF8F8BD3EFD65DEC534F89E7BD4C55FCD1CA10B1ED9AF6C07057C3'
    } finally { $sha.Dispose() }
}

function Load-Config {
    $c = New-DefaultConfig
    if (Test-Path -LiteralPath $script:ConfigPath -PathType Leaf) {
        try {
            $j = Get-Content -LiteralPath $script:ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
            foreach ($p in $j.PSObject.Properties) { if ($c.Contains($p.Name)) { $c[$p.Name] = $p.Value } }
            $c.WorkDays = @(@($c.WorkDays) | ForEach-Object { [int]$_ })
            if (Get-SettingsValidation $c) { throw '提醒时间设置无效。' }
            $script:ConfigLoaded = $true
        } catch {
            Write-Log ('读取 config.json 失败，使用默认设置: ' + $_.Exception.Message)
            $c = New-DefaultConfig
        }
    }
    $c.Quotes   = @(@($c.Quotes) | Where-Object { $_ -and "$_".Trim() })
    $c.Tips     = @(@($c.Tips) | Where-Object { $_ -and "$_".Trim() })
    if ($c.Quotes.Count -eq 0 -or (Test-OldDefaultQuotes $c.Quotes)) { $c.Quotes = $script:DefaultQuotes }
    if ($c.Tips.Count -eq 0)   { $c.Tips = $script:DefaultTips }
    if ($c.StandMode -ne 'FullBody') { $c.StandMode = 'Desk' }
    return $c
}

function Save-Config($c) {
    $draftPath = $script:ConfigPath + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    try {
        $json = $c | ConvertTo-Json -Depth 5
        [System.IO.File]::WriteAllText($draftPath, $json, (New-Object System.Text.UTF8Encoding($false)))
        if ([System.IO.File]::Exists($script:ConfigPath)) {
            [System.IO.File]::Replace($draftPath, $script:ConfigPath, [NullString]::Value)
        } else {
            [System.IO.File]::Move($draftPath, $script:ConfigPath)
        }
        return $true
    } catch { Write-Log ('保存设置失败: ' + $_.Exception.Message); return $false }
    finally { try { [System.IO.File]::Delete($draftPath) } catch {} }
}

function Copy-Config($c) {
    $n = [ordered]@{}
    foreach ($k in $c.Keys) { $n[$k] = $c[$k] }
    return $n
}

function Test-Autostart {
    return ([IO.File]::Exists($script:StartupLnk) -or [IO.File]::Exists($script:LegacyStartupLnk))
}

function Set-Autostart([bool]$on) {
    try {
        if ($on) {
            $ws = New-Object -ComObject WScript.Shell
            $sc = $ws.CreateShortcut($script:StartupLnk)
            if ($script:PortableExe) {
                $sc.TargetPath = $script:PortableExe
                $sc.Arguments = '-Background'
                $sc.IconLocation = $script:PortableExe + ',0'
            } else {
                $sc.TargetPath = Join-Path $env:WINDIR 'System32\wscript.exe'
                $sc.Arguments = '"' + (Join-Path $AppDir 'Start-CtrlAltChill.vbs') + '" -Background'
            }
            $sc.Description = $script:AppName
            $sc.WorkingDirectory = $AppDir
            $sc.Save()
        } elseif ([IO.File]::Exists($script:StartupLnk)) {
            Remove-Item -LiteralPath $script:StartupLnk -Force -ErrorAction Stop
        }
        if ([IO.File]::Exists($script:LegacyStartupLnk)) {
            Remove-Item -LiteralPath $script:LegacyStartupLnk -Force -ErrorAction Stop
        }
        return $true
    } catch { Write-Log ('设置开机启动失败: ' + $_.Exception.Message); return $false }
}

# ---------- 时间规则 ----------
function ConvertTo-TOD([string]$s) { return [TimeSpan]::Parse($s) }

function Get-ReminderTimes($c) {
    # 从「上班时间 + 间隔」开始，到下班前为止；落在午休时段（含两端）的跳过
    $s  = ConvertTo-TOD $c.WorkStart
    $e  = ConvertTo-TOD $c.WorkEnd
    $iv = [TimeSpan]::FromMinutes([Math]::Max(5, [int]$c.IntervalMinutes))
    $ls = ConvertTo-TOD $c.LunchStart
    $le = ConvertTo-TOD $c.LunchEnd
    $t = $s + $iv
    while ($t -lt $e) {
        if (-not ($c.LunchEnabled -and $t -ge $ls -and $t -le $le)) { $t }
        $t = $t + $iv
    }
}

function Test-WorkTime([datetime]$t) {
    $c = $script:C
    if (@($c.WorkDays) -notcontains [int]$t.DayOfWeek) { return $false }
    $tod = $t.TimeOfDay
    if ($tod -lt (ConvertTo-TOD $c.WorkStart) -or $tod -ge (ConvertTo-TOD $c.WorkEnd)) { return $false }
    if ($c.LunchEnabled -and $tod -ge (ConvertTo-TOD $c.LunchStart) -and $tod -lt (ConvertTo-TOD $c.LunchEnd)) { return $false }
    return $true
}

function Get-NextDue([datetime]$from) {
    $times = @(Get-ReminderTimes $script:C)
    for ($d = 0; $d -lt 10; $d++) {
        $day = $from.Date.AddDays($d)
        if (@($script:C.WorkDays) -notcontains [int]$day.DayOfWeek) { continue }
        foreach ($t in $times) {
            $dt = $day.Add($t)
            if ($dt -gt $from) { return $dt }
        }
    }
    return $from.AddDays(1)
}

function Format-Due([datetime]$dt) {
    if ($dt.Date -eq (Get-Date).Date) { return $dt.ToString('HH:mm') }
    return $dt.ToString('MM-dd HH:mm')
}

# ---------- 随机素材 ----------
function Get-RandomItem($list) {
    $arr = @($list)
    if ($arr.Count -eq 0) { return $null }
    return $arr[(Get-Random -Maximum $arr.Count)]
}

function New-QuoteContext($config) {
    $choices = @($config.Quotes | Where-Object { $_ -ne $script:LastLocalQuote })
    if ($choices.Count -eq 0) { $choices = @($config.Quotes) }
    $script:LastLocalQuote = Get-RandomItem $choices
    $request = $null
    if ($config.UseOnlineQuotes -and $script:OnlineQuotesAvailable) {
        $request = [CtrlAltChill.OnlineQuotes]::FetchAsync()
    }
    return @{ Text = $script:LastLocalQuote; Source = ''; SourceUrl = ''; Request = $request }
}

function Update-QuoteView($window, $quote) {
    if ($quote.Request -and $quote.Request.IsCompleted) {
        if ($quote.Request.Status -eq 'RanToCompletion' -and $quote.Request.Result) {
            $quote.Text = $quote.Request.Result.Text
            $quote.Source = $quote.Request.Result.Source
            $quote.SourceUrl = $quote.Request.Result.SourceUrl
        }
        $quote.Request = $null
    }
    $text = $window.FindName('Quote')
    if ($text.Text -ne $quote.Text) { $text.Text = $quote.Text }
    $source = $window.FindName('QuoteAttribution')
    if ($source.Text -ne $quote.Source) {
        $source.Text = $quote.Source
        $source.Visibility = if ($quote.Source) { 'Visible' } else { 'Collapsed' }
    }
    $source.ToolTip = if ($quote.SourceUrl) { $quote.SourceUrl } else { $null }
}
function Get-MediaFiles([string]$dir, [string[]]$exts) {
    if (-not $dir -or -not (Test-Path -LiteralPath $dir)) { return @() }
    return @(Get-ChildItem -LiteralPath $dir -File -Recurse -ErrorAction SilentlyContinue |
             Where-Object { $exts -contains $_.Extension.ToLower() })
}

function Open-MediaFolder([string]$path) {
    try {
        [void][System.IO.Directory]::CreateDirectory($path)
        Start-Process explorer.exe ('"' + $path + '"')
    } catch {
        Write-Log ('无法打开素材文件夹: ' + $_.Exception.Message)
        (Get-SC 'ErrText').Text = '无法打开素材文件夹。请把程序放到可写入的目录，再重试。'
    }
}
$script:ImgExts = @('.jpg', '.jpeg', '.png', '.bmp')
$script:VidExts = @('.mp4', '.wmv', '.avi')
function Get-RandomWallpaper {
    $files = Get-MediaFiles $script:WallDir $script:ImgExts
    if ($files.Count -eq 0 -and $script:C.UseWindowsWallpapers) {
        $files = Get-MediaFiles (Join-Path $env:WINDIR 'Web\Wallpaper') $script:ImgExts
    }
    $f = Get-RandomItem $files
    if ($f) { return $f.FullName }
    return $null
}
function Get-RandomVideo {
    $f = Get-RandomItem (Get-MediaFiles $script:VideoDir $script:VidExts)
    if ($f) { return $f.FullName }
    return $null
}
function New-Color([string]$hex) {
    return [System.Windows.Media.Color]([System.Windows.Media.ColorConverter]::ConvertFromString($hex))
}
function New-BackgroundBrush([string]$path) {
    if ($path) {
        try {
            $bmp = New-Object System.Windows.Media.Imaging.BitmapImage
            $bmp.BeginInit()
            $bmp.CacheOption = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
            $bmp.DecodePixelWidth = 1920
            $bmp.UriSource = New-Object System.Uri($path)
            $bmp.EndInit()
            $bmp.Freeze()
            $b = New-Object System.Windows.Media.ImageBrush($bmp)
            $b.Stretch = [System.Windows.Media.Stretch]::UniformToFill
            return $b
        } catch { }
    }
    return [System.Windows.Media.LinearGradientBrush]::new((New-Color '#637965'), (New-Color '#31554A'), 36.0)
}

# ---------- 共享屏幕 / 录屏时对别人隐藏窗口 ----------
function Set-WindowIcon($w) {
    if ($script:WpfIcon) { try { $w.Icon = $script:WpfIcon } catch { } }
}

function Protect-Window($w) {
    Set-WindowIcon $w
    if (-not $script:C.HideWhenSharing -or -not $script:NativeOk) { return }
    $w.Add_SourceInitialized({
        param($s, $e)
        try {
            $h = (New-Object System.Windows.Interop.WindowInteropHelper($s)).Handle
            [CtrlAltChill.Desktop]::ExcludeFromCapture($h)
        } catch { }
    })
}

# ---------- 共享界面资源 ----------
function Read-UiResource([string]$name) {
    if (-not $script:PortableExe) { return [System.IO.File]::ReadAllText((Join-Path $script:UiDir $name)) }
    $stream = [System.Reflection.Assembly]::GetEntryAssembly().GetManifestResourceStream('ui.' + $name)
    if (-not $stream) { throw "Missing UI resource: $name" }
    $reader = New-Object System.IO.StreamReader($stream)
    try { return $reader.ReadToEnd() } finally { $reader.Dispose() }
}

$script:ThemeXaml = Read-UiResource 'Theme.xaml'

# The app, its executable icon and its tray icon share the vector from the theme.
$script:AppIconStream = $null
if ($script:PortableExe) {
    $script:AppIcon = [System.Drawing.Icon]::ExtractAssociatedIcon($script:PortableExe)
} else {
    . (Join-Path $AppDir 'tools\Icon-Resources.ps1')
    $script:AppIconStream = New-AppIconStream $script:ThemeXaml @(16, 32, 48)
    $script:AppIcon = [System.Drawing.Icon]::new($script:AppIconStream)
}
$script:WpfIcon = [System.Windows.Interop.Imaging]::CreateBitmapSourceFromHIcon($script:AppIcon.Handle,
    [System.Windows.Int32Rect]::Empty, [System.Windows.Media.Imaging.BitmapSizeOptions]::FromEmptyOptions())

function New-XamlWindow([string]$xaml) {
    return [System.Windows.Markup.XamlReader]::Parse($xaml.Replace('<!--THEME-->', $script:ThemeXaml))
}

function Enable-WindowGlass($w) {
    if (-not $script:NativeOk -or -not [CtrlAltChill.Desktop]::CanUseAcrylic -or [System.Windows.SystemParameters]::HighContrast) { return }
    # DWM backdrops require a regular HWND rather than a WPF layered window.
    $w.AllowsTransparency = $false
    $w.FindName('GlassFrame').Margin = [System.Windows.Thickness]::new(0)
    $w.FindName('GlassFrame').CornerRadius = [System.Windows.CornerRadius]::new(0)
    $w.Add_SourceInitialized({
        param($sender, $e)
        try {
            $handle = [System.Windows.Interop.WindowInteropHelper]::new($sender).Handle
            if ([CtrlAltChill.Desktop]::ApplyAcrylic($handle)) {
                $sender.FindName('GlassFrame').Background = $sender.FindResource('AcrylicTint')
            }
        } catch { Write-Log ('无法启用系统毛玻璃: ' + $_.Exception.Message) }
    })
}

$WarnXaml = Read-UiResource 'Warning.xaml'

function Show-Warning($quote) {
    $c = $script:C
    $warnSec = [int]$c.WarnSeconds
    if ($script:TestMode) { $warnSec = 15 }
    $breakText = "$($c.BreakMinutes) 分钟"
    if ($script:TestMode) { $breakText = '30 秒' }

    $w = New-XamlWindow $WarnXaml
    Enable-WindowGlass $w
    Protect-Window $w
    $script:W = @{
        Win = $w; Left = $warnSec; Result = 'skip'; Timer = $null
        Cd = $w.FindName('Countdown'); Quote = $quote
        Duration = $warnSec; Clock = [System.Diagnostics.Stopwatch]::StartNew()
    }
    Update-QuoteView $w $quote
    $w.FindName('BreakDuration').Text = '休息 ' + $breakText
    $progress = $w.FindName('WarningProgress')
    $progress.Maximum = [Math]::Max(1, $warnSec)
    $progress.Value = $warnSec
    if ($warnSec -eq 0) { $progress.Visibility = 'Collapsed' }
    if ($warnSec -gt 0) {
        $w.FindName('Msg').Text = "倒计时结束后自动进入 $breakText 休息。正在开重要会议的话，可以推迟或跳过本次。"
        $script:W.Cd.Text = "$warnSec 秒后开始休息"
    } else {
        $w.FindName('Msg').Text = "起来休息 $breakText 吧。正在开重要会议的话，可以推迟或跳过本次。"
        $script:W.Cd.Text = '选一个吧（不会自动开始）'
    }
    $info = $w.FindName('Info')
    if ($script:SnoozeCount -gt 0) { $info.Text = "本次已推迟 $($script:SnoozeCount) 次 · 按 Esc 跳过" } else { $info.Text = '忙的时候可以推迟 · 按 Esc 跳过本次' }

    $click = {
        param($sender, $e)
        $script:W.Result = [string]$sender.Tag
        $script:W.Win.Close()
    }
    $panel = $w.FindName('Buttons')
    $btnStyle = $w.FindResource('Btn')
    foreach ($m in @(10, 30)) {
        $b = New-Object System.Windows.Controls.Button
        $b.Content = "推迟 $m 分钟"
        $b.Margin = New-Object System.Windows.Thickness(0, 0, 6, 0)
        $b.Tag = "snooze:$m"
        $b.Style = $btnStyle
        $b.Add_Click($click)
        [void]$panel.Children.Add($b)
    }
    $skip = New-Object System.Windows.Controls.Button
    $skip.Content = '跳过本次'
    $skip.Tag = 'skip'
    $skip.Style = $btnStyle
    $skip.Add_Click($click)
    [void]$panel.Children.Add($skip)
    $w.FindName('BtnStart').Add_Click($click)
    $w.FindName('BtnDismiss').Add_Click($click)
    $w.Add_KeyDown({ param($sender, $e) if ($e.Key -eq [System.Windows.Input.Key]::Escape) { $script:W.Result = 'skip'; $script:W.Win.Close(); $e.Handled = $true } })

    # 窗口可拖动
    $w.FindName('WarningHeader').Add_MouseLeftButtonDown({ param($s, $e) try { $script:W.Win.DragMove() } catch { } })

    $t = New-Object System.Windows.Threading.DispatcherTimer
    $t.Interval = [TimeSpan]::FromMilliseconds(220)
    $t.Add_Tick({
        $s = $script:W
        if ($s.Quote.Request) { Update-QuoteView $s.Win $s.Quote }
        if ($s.Duration -eq 0) { return }
        $left = [int][Math]::Ceiling($s.Duration - $s.Clock.Elapsed.TotalSeconds)
        if ($left -eq $s.Left) { return }
        $s.Left = [Math]::Max(0, $left)
        $s.Win.FindName('WarningProgress').Value = $s.Left
        if ($s.Left -le 0) {
            $s.Timer.Stop()
            $s.Result = 'start'
            $s.Win.Close()
        } else {
            $s.Cd.Text = "$($s.Left) 秒后开始休息"
        }
    })
    $script:W.Timer = $t
    $w.Add_Closed({ $script:W.Timer.Stop() })
    $w.Add_ContentRendered({ param($s, $e) $s.Activate() | Out-Null })
    $t.Start()
    [void]$w.ShowDialog()
    $t.Stop()
    $result = [string]$script:W.Result
    $script:W = $null
    return $result
}

# ---------- 全屏休息 ----------
$BreakXaml = Read-UiResource 'Break.xaml'

function Stop-BreakCamera($breakState) {
    if (-not $breakState.Camera) { return }
    $breakState.Camera.Stop()
    $breakState.Camera = $null
}

function Close-AllBreakWindows {
    $b = $script:B
    if (-not $b) { return }
    $b.AllowClose = $true
    if ($b.Timer) { $b.Timer.Stop() }
    Stop-BreakCamera $b
    if ($b.Video) { try { $b.Video.Stop(); $b.Video.Close() } catch { } }
    foreach ($x in @($b.Windows)) { if ($x -ne $b.Main) { try { $x.Close() } catch { } } }
    try { $b.Main.Close() } catch { }
}

function Update-MuteButton {
    $b = $script:B
    if ($b.Video.IsMuted) { $b.MuteBtn.Content = '打开声音（建议戴耳机）' }
    else                  { $b.MuteBtn.Content = '关闭声音' }
}

function Show-BreakTip($b) {
    $tip = $b.Tips[$b.TipIdx]
    $credit = $b.Main.FindName('TipAttribution')
    if ($b.TipsOnline) {
        $b.Tip.Text = $tip.Text
        $credit.Text = '资料 · ' + $tip.Source
        $credit.Visibility = 'Visible'
        $script:LastOnlineTip = $tip.Text
    } else {
        $b.Tip.Text = $tip
        $credit.Visibility = 'Collapsed'
    }
}

function Move-BreakTip($b) {
    $b.TipIdx = ($b.TipIdx + 1) % $b.Tips.Count
    $b.NextTipAt = $b.Clock.Elapsed.TotalSeconds + 20
    Show-BreakTip $b
}

function Update-OnlineBreakTips($b) {
    $request = $b.TipRequest
    if (-not $request -or -not $request.IsCompleted) { return }
    $b.TipRequest = $null
    if ($request.Status -ne [System.Threading.Tasks.TaskStatus]::RanToCompletion) { return }
    $tips = @($request.Result)
    if ($tips.Count -eq 0) { return }
    $tips = @(Get-Random -InputObject $tips -Count $tips.Count)
    if ($tips.Count -gt 1 -and $tips[0].Text -eq $script:LastOnlineTip) {
        $tips = @($tips[1..($tips.Count - 1)]) + @($tips[0])
    }
    $b.Tips = $tips
    $b.TipsOnline = $true
    $b.TipIdx = 0
    $b.NextTipAt = $b.Clock.Elapsed.TotalSeconds + 20
    Show-BreakTip $b
}

function Start-BreakTipRefresh($b) {
    if ($b.UseOnlineTips -and $script:OnlineTipsAvailable) {
        $b.TipRequest = [CtrlAltChill.OnlineTips]::FetchAsync()
        Update-OnlineBreakTips $b
    }
}

function Start-BreakCountdown($b, [string]$verification = '') {
    if ($b.Clock) { return }
    Stop-BreakCamera $b
    $b.WaitingForStand = $false
    $w = $b.Main
    $w.FindName('RestBody').Visibility = 'Visible'
    $w.FindName('StandPanel').Visibility = 'Collapsed'
    $w.FindName('BtnSkipVerification').Visibility = 'Collapsed'
    $w.FindName('BtnNextTip').Visibility = if ($b.HasVideo) { 'Collapsed' } else { 'Visible' }
    $w.FindName('BtnMute').Visibility = if ($b.HasVideo) { 'Visible' } else { 'Collapsed' }
    $w.FindName('BreakHint').Text = '结束后自动返回 · 按 Esc 可提前结束'
    $w.FindName('ModeLabel').Text = switch ($verification) {
        'Confirmed' { if ($b.DeskMode) { '检测到起身 · 休息中' } else { '起身已确认 · 休息中' } }
        'Skipped' { '休息中 · 已跳过起身检测' }
        default { if ($b.Preview) { '休息预览' } else { '休息中' } }
    }
    $b.Clock = [System.Diagnostics.Stopwatch]::StartNew()
    if ($b.HasVideo) { try { $b.Video.Play() } catch { } } else { Start-BreakTipRefresh $b }
}

function Update-StandingCheck($b) {
    $status = if ($b.Camera) { [string]$b.Camera.State } else { 'Unavailable' }
    if ($status -eq $b.CameraStatus) { return }
    $b.CameraStatus = $status
    if ($status -eq 'Confirmed') {
        Start-BreakCountdown $b 'Confirmed'
        return
    }
    $cameraLabel = '摄像头正在使用 · 仅本机'
    $framing = '侧对摄像头，让肩、髋、膝和脚踝都入镜。'
    if ($b.DeskMode) { $framing = '按平时的位置坐好，看到提示后自然起身。' }
    switch ($status) {
        'Starting' {
            $cameraLabel = '正在准备摄像头'
            $title = '先坐稳，再起身'
            $helpText = $framing
        }
        'FrameBody' {
            $title = if ($b.DeskMode) { '请先坐回镜头前' } else { '请让身体完整入镜' }
            $helpText = if ($b.DeskMode) { '坐着时让镜头看见脸和肩膀，等提示后起身。' } else { $framing }
        }
        'SitStill' {
            $title = '请先坐稳片刻'
            $helpText = if ($b.DeskMode) { '保持平时的坐姿，记录好位置后会提示你起身。' } else { '程序会先确认坐姿，再提示你起身。' }
        }
        'StandUp' {
            $title = if ($b.DeskMode) { '坐姿参照已记录，请起身' } else { '坐姿已确认，请起身' }
            $helpText = if ($b.DeskMode) { '自然站起来，接着就可以去接水或走走。' } else { '保持侧身和双脚入镜，站直后稍停片刻。' }
        }
        'Rising' {
            $title = '正在识别起身'
            $helpText = '按平常的速度起身就好，起身后可以直接走动。'
        }
        'HoldStanding' {
            $title = '请站稳片刻'
            $helpText = '检测完成后会关闭摄像头，并开始休息计时。'
        }
        'Blocked' {
            $cameraLabel = '无法访问摄像头'
            $title = '本次未确认起身'
            $helpText = 'Windows 未允许摄像头访问。你可以跳过检测并开始休息。'
        }
        'TimedOut' {
            $cameraLabel = '摄像头已关闭'
            $title = '本次未确认起身'
            $helpText = '等待时间已到。你可以跳过检测，开始休息。'
        }
        default {
            $cameraLabel = '摄像头不可用'
            $title = '本次未确认起身'
            $helpText = '未找到可用摄像头或摄像头无法开启。你可以跳过检测并开始休息。'
        }
    }
    $b.Main.FindName('CameraLabel').Text = $cameraLabel
    $b.Main.FindName('StandTitle').Text = $title
    $b.Main.FindName('StandHelp').Text = $helpText
}

function Show-Break([int]$Seconds = 0, $QuoteContext = $null) {
    $c = $script:C
    $tips = @($c.Tips)
    $totalSec = $Seconds
    if ($totalSec -le 0) {
        if ($script:TestMode) { $totalSec = 30 } else { $totalSec = [int]([double]$c.BreakMinutes * 60) }
    }
    if ($totalSec -lt 5) { $totalSec = 5 }
    if (-not $QuoteContext) { $QuoteContext = New-QuoteContext $c }
    $verify = ($Seconds -eq 0 -and -not $script:TestMode -and $script:CameraAvailable -and $c.VerifyStanding)
    $bg = New-BackgroundBrush (Get-RandomWallpaper)
    $videoPath = Get-RandomVideo
    $script:B = @{
        Left = $totalSec; AllowClose = $false; Windows = New-Object System.Collections.ArrayList
        Main = $null; Cd = $null; Tip = $null; Video = $null; MuteBtn = $null; Progress = $null
        TipIdx = 0; NextTipAt = 20; HasVideo = $false; Timer = $null; Tips = $tips
        TipsOnline = $false; TipRequest = $null; UseOnlineTips = [bool]$c.UseOnlineTips
        Total = $totalSec; Clock = $null; Quote = $QuoteContext; Completed = $false
        Preview = ($Seconds -gt 0); WaitingForStand = $verify; Camera = $null; CameraStatus = ''
        DeskMode = ($c.StandMode -ne 'FullBody')
    }
    $screens = [System.Windows.Forms.Screen]::AllScreens
    $primary = [System.Windows.Forms.Screen]::PrimaryScreen
    $scale = 1.0
    try { $scale = $primary.Bounds.Width / [System.Windows.SystemParameters]::PrimaryScreenWidth } catch { }
    if ($scale -le 0) { $scale = 1.0 }
    $closing = {
        param($s, $e)
        if (-not $script:B.AllowClose) { $e.Cancel = $true }
    }
    foreach ($sc in $screens) {
        $w = New-XamlWindow $BreakXaml
        Protect-Window $w
        $w.WindowStartupLocation = [System.Windows.WindowStartupLocation]::Manual
        $w.Left   = $sc.Bounds.Left / $scale
        $w.Top    = $sc.Bounds.Top / $scale
        $w.Width  = $sc.Bounds.Width / $scale
        $w.Height = $sc.Bounds.Height / $scale
        $w.FindName('Bg').Fill = $bg
        $w.Add_Loaded({ param($s, $e) $s.WindowState = [System.Windows.WindowState]::Maximized })
        $w.Add_Closing($closing)
        if ($sc.DeviceName -eq $primary.DeviceName -and -not $script:B.Main) {
            $script:B.Main = $w
            $script:B.Cd   = $w.FindName('Countdown')
            $script:B.Progress = $w.FindName('BreakProgress')
            $script:B.Progress.Maximum = $totalSec
            $script:B.Progress.Value = $totalSec
            if ($script:B.Preview) { $w.FindName('ModeLabel').Text = '休息预览'; $w.FindName('BtnEnd').Content = '结束预览' }
            if ($verify) {
                $w.FindName('ModeLabel').Text = '起身确认'
                $w.FindName('StandPanel').Visibility = 'Visible'
                $w.FindName('RestBody').Visibility = 'Collapsed'
                $w.FindName('BtnNextTip').Visibility = 'Collapsed'
                $w.FindName('BtnSkipVerification').Visibility = 'Visible'
                $w.FindName('BreakHint').Text = '画面不保存或上传 · 按 Esc 可结束本次休息'
                if ($script:B.DeskMode) { $w.FindName('StandHelp').Text = '按平时的位置坐好，看到提示后自然起身。' }
            }
            $script:B.Tip  = $w.FindName('Tip')
            $script:B.Video = $w.FindName('Video')
            $script:B.MuteBtn = $w.FindName('BtnMute')
            Update-QuoteView $w $QuoteContext
            $w.FindName('BtnEnd').Add_Click({ Close-AllBreakWindows })
            $w.FindName('BtnSkipVerification').Add_Click({ Start-BreakCountdown $script:B 'Skipped' })
            $w.Add_KeyDown({ param($sender, $e) if ($e.Key -eq [System.Windows.Input.Key]::Escape) { Close-AllBreakWindows; $e.Handled = $true } })
            $w.FindName('BtnNextTip').Add_Click({ if ($script:B.Clock) { Move-BreakTip $script:B } })
            $script:B.Cd.Text = '{0:00}:{1:00}' -f [math]::Floor($totalSec / 60), ($totalSec % 60)
            if ($videoPath) {
                $script:B.HasVideo = $true
                $w.FindName('BtnNextTip').Visibility = 'Collapsed'
                $w.FindName('VideoBox').Visibility = 'Visible'
                $script:B.Tip.Visibility = 'Collapsed'
                $v = $script:B.Video
                $v.IsMuted = [bool]$c.VideoMuted
                $v.Source = New-Object System.Uri($videoPath)
                $v.Add_MediaEnded({ param($s, $e) $s.Position = [TimeSpan]::Zero; $s.Play() })
                $v.Add_MediaFailed({
                    # 视频无法播放时，改为显示动作提示
                    $b = $script:B
                    if (-not $b -or -not $b.HasVideo -or $b.AllowClose) { return }
                    $b.HasVideo = $false
                    if (-not $b.WaitingForStand) { $b.Main.FindName('BtnNextTip').Visibility = 'Visible' }
                    $b.Main.FindName('VideoBox').Visibility = 'Collapsed'
                    $b.MuteBtn.Visibility = 'Collapsed'
                    Show-BreakTip $b
                    $b.Tip.Visibility = 'Visible'
                    if ($b.Clock) {
                        $b.NextTipAt = $b.Clock.Elapsed.TotalSeconds + 20
                        Start-BreakTipRefresh $b
                    }
                })
                $script:B.MuteBtn.Add_Click({
                    $script:B.Video.IsMuted = -not $script:B.Video.IsMuted
                    Update-MuteButton
                })
                Update-MuteButton
            } else {
                Show-BreakTip $script:B
            }
            $w.Add_ContentRendered({
                $b = $script:B
                if (-not $b.WaitingForStand) { Start-BreakCountdown $b; return }
                try { $b.Camera = [CtrlAltChill.StandCamera]::Start($b.DeskMode) } catch { }
                Update-StandingCheck $b
            })
        } else {
            $w.FindName('Main').Visibility = 'Collapsed'
            $w.FindName('Side').Visibility = 'Visible'
        }
        [void]$script:B.Windows.Add($w)
    }
    $t = New-Object System.Windows.Threading.DispatcherTimer
    $t.Interval = [TimeSpan]::FromMilliseconds(220)
    $t.Add_Tick({
        $b = $script:B
        if (-not $b -or $b.AllowClose) { return }
        if ($b.Quote.Request) { Update-QuoteView $b.Main $b.Quote }
        if ($b.WaitingForStand) { Update-StandingCheck $b; return }
        if (-not $b.Clock) { return }
        $elapsed = $b.Clock.Elapsed.TotalSeconds
        $remaining = [int][Math]::Ceiling($b.Total - $elapsed)
        if ($remaining -le 0) { $b.Completed = $true; Close-AllBreakWindows; return }
        Update-OnlineBreakTips $b
        if ($remaining -eq $b.Left) { return }
        $b.Left = $remaining
        $b.Progress.Value = $remaining
        $b.Cd.Text = '{0:00}:{1:00}' -f [math]::Floor($b.Left / 60), ($b.Left % 60)
        if (-not $b.HasVideo -and $elapsed -ge $b.NextTipAt) {
            Move-BreakTip $b
        }
        foreach ($x in @($b.Windows)) { $x.Topmost = $true }
        if (-not $b.Main.IsActive) { try { $b.Main.Activate() | Out-Null } catch { } }
    })
    $script:B.Timer = $t
    try {
        foreach ($x in @($script:B.Windows)) { if ($x -ne $script:B.Main) { $x.Show() } }
        $t.Start()
        [void]$script:B.Main.ShowDialog()
        return $script:B.Completed
    } finally {
        Close-AllBreakWindows
        $script:B = $null
    }
}

# =====================================================================
#  设置窗口
# =====================================================================
$SettingsXaml = Read-UiResource 'Settings.xaml'

$script:PageInfo = @{
    Time  = @('提醒时间', '安排工作时段，让休息自然地插进一天。')
    Break = @('休息方式', '设置休息时长、提醒方式和自动启动。')
    Text  = @('语录与动作', '写下你希望在提醒和休息时看到的内容。')
    Media = @('壁纸与视频', '加入喜欢的图片和视频，休息时随机播放。')
}

function Get-SC([string]$name) { return $script:S.Win.FindName($name) }

function Get-TimeOptions {
    for ($m = 6 * 60; $m -lt 24 * 60; $m += 15) { '{0:00}:{1:00}' -f [math]::Floor($m / 60), ($m % 60) }
}

function Set-ComboTime($cb, [string]$val) {
    $cb.Items.Clear()
    $opts = @(Get-TimeOptions)
    if ($opts -notcontains $val) { $opts = @($opts + $val | Sort-Object) }
    foreach ($o in $opts) { [void]$cb.Items.Add($o) }
    $cb.SelectedItem = $val
}

function Update-StepText([string]$k) {
    $st = $script:S.Step[$k]
    $txt = Get-SC ($k + 'Val')
    if ($st.Val -eq 0 -and $st.Zero) { $txt.Text = $st.Zero } else { $txt.Text = [string]$st.Val }
    (Get-SC ($k + 'Minus')).IsEnabled = ($st.Val -gt $st.Min)
    (Get-SC ($k + 'Plus')).IsEnabled = ($st.Val -lt $st.Max)
}

function Set-SettingsForm($c, [bool]$autoOn) {
    $script:S.Ready = $false
    Set-ComboTime (Get-SC 'StartBox') $c.WorkStart
    Set-ComboTime (Get-SC 'EndBox') $c.WorkEnd
    Set-ComboTime (Get-SC 'LunchStartBox') $c.LunchStart
    Set-ComboTime (Get-SC 'LunchEndBox') $c.LunchEnd
    (Get-SC 'LunchOn').IsChecked = [bool]$c.LunchEnabled
    for ($i = 0; $i -le 6; $i++) { (Get-SC ('Day' + $i)).IsChecked = (@($c.WorkDays) -contains $i) }
    $script:S.Step.Iv.Val    = [int]$c.IntervalMinutes
    $script:S.Step.Break.Val = [int][Math]::Max(1, [Math]::Round([double]$c.BreakMinutes))
    $script:S.Step.Warn.Val  = [int]$c.WarnSeconds
    $script:S.Step.Idle.Val  = [int]$c.IdleSkipMinutes
    foreach ($k in @($script:S.Step.Keys)) { Update-StepText $k }
    (Get-SC 'HideShare').IsChecked = [bool]$c.HideWhenSharing
    (Get-SC 'AutoStart').IsChecked = $autoOn
    (Get-SC 'WinWall').IsChecked = [bool]$c.UseWindowsWallpapers
    (Get-SC 'Muted').IsChecked = [bool]$c.VideoMuted
    (Get-SC 'OnlineQuotes').IsChecked = [bool]$c.UseOnlineQuotes
    (Get-SC 'OnlineTips').IsChecked = [bool]$c.UseOnlineTips
    (Get-SC 'VerifyStanding').IsChecked = ($script:CameraAvailable -and $c.VerifyStanding)
    (Get-SC 'StandMode').SelectedValue = $c.StandMode
    (Get-SC 'QuotesBox').Text = (@($c.Quotes) -join "`r`n")
    (Get-SC 'TipsBox').Text = (@($c.Tips) -join "`r`n")
    $script:S.Ready = $true
    Update-SettingsPreview
}

function Read-SettingsForm {
    $n = Copy-Config $script:C
    $n.WorkStart = [string](Get-SC 'StartBox').SelectedItem
    $n.WorkEnd = [string](Get-SC 'EndBox').SelectedItem
    $n.LunchEnabled = [bool](Get-SC 'LunchOn').IsChecked
    $n.LunchStart = [string](Get-SC 'LunchStartBox').SelectedItem
    $n.LunchEnd = [string](Get-SC 'LunchEndBox').SelectedItem
    $n.WorkDays = @(0..6 | Where-Object { [bool](Get-SC ('Day' + $_)).IsChecked })
    $n.IntervalMinutes = $script:S.Step.Iv.Val
    $n.BreakMinutes = $script:S.Step.Break.Val
    $n.WarnSeconds = $script:S.Step.Warn.Val
    $n.IdleSkipMinutes = $script:S.Step.Idle.Val
    $n.HideWhenSharing = [bool](Get-SC 'HideShare').IsChecked
    $n.UseWindowsWallpapers = [bool](Get-SC 'WinWall').IsChecked
    $n.VideoMuted = [bool](Get-SC 'Muted').IsChecked
    $n.UseOnlineQuotes = [bool](Get-SC 'OnlineQuotes').IsChecked
    $n.UseOnlineTips = [bool](Get-SC 'OnlineTips').IsChecked
    if ($script:CameraAvailable) { $n.VerifyStanding = [bool](Get-SC 'VerifyStanding').IsChecked }
    $n.StandMode = [string](Get-SC 'StandMode').SelectedValue
    $q = @((Get-SC 'QuotesBox').Text -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    $t = @((Get-SC 'TipsBox').Text -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if ($q.Count -eq 0) { $q = $script:DefaultQuotes }
    if ($t.Count -eq 0) { $t = $script:DefaultTips }
    $n.Quotes = $q
    $n.Tips = $t
    return $n
}

function Get-SettingsSignature($config = (Read-SettingsForm)) {
    return ([ordered]@{ Config = $config; AutoStart = [bool](Get-SC 'AutoStart').IsChecked } | ConvertTo-Json -Depth 8 -Compress)
}

function Get-SettingsValidation($n) {
    if ((ConvertTo-TOD $n.WorkEnd) -le (ConvertTo-TOD $n.WorkStart)) {
        return @{ Message = '下班时间需要晚于上班时间。'; Control = 'EndBox' }
    }
    if ($n.LunchEnabled -and (ConvertTo-TOD $n.LunchEnd) -le (ConvertTo-TOD $n.LunchStart)) {
        return @{ Message = '午休结束时间需要晚于开始时间。'; Control = 'LunchEndBox' }
    }
    if (@($n.WorkDays).Count -eq 0) { return @{ Message = '至少选择一天接收提醒。'; Control = 'Day1' } }
    if (@(Get-ReminderTimes $n).Count -eq 0) {
        return @{ Message = '当前时段里没有提醒，请缩短间隔或调整工作、午休时间。'; Control = 'IvMinus' }
    }
    return $null
}

function Update-SettingsPreview {
    if (-not $script:S -or -not $script:S.Ready) { return }
    $n = Read-SettingsForm
    (Get-SC 'LunchRow').IsEnabled = [bool]$n.LunchEnabled
    if ($n.LunchEnabled) { (Get-SC 'LunchRow').Opacity = 1 } else { (Get-SC 'LunchRow').Opacity = 0.45 }
    (Get-SC 'StandModeHelp').Text = if ($n.StandMode -eq 'FullBody') {
        '侧对镜头，肩、髋、膝和脚踝都要看得见。'
    } else { '按平时的位置坐好，起身后可以直接走动。' }
    $panel = Get-SC 'PreviewPanel'
    $panel.Children.Clear()
    $times = @()
    if ((ConvertTo-TOD $n.WorkEnd) -gt (ConvertTo-TOD $n.WorkStart)) { $times = @(Get-ReminderTimes $n) }
    foreach ($t in $times) {
        $chip = New-Object System.Windows.Controls.Border
        $chip.CornerRadius = New-Object System.Windows.CornerRadius(9)
        $chip.Background = $script:S.ChipBrush
        $chip.Padding = New-Object System.Windows.Thickness(11, 6, 11, 6)
        $chip.Margin = New-Object System.Windows.Thickness(0, 0, 8, 8)
        $tb = New-Object System.Windows.Controls.TextBlock
        $tb.Text = $t.ToString('hh\:mm')
        $tb.FontSize = 14
        $tb.FontFamily = New-Object System.Windows.Media.FontFamily('Segoe UI')
        $tb.FontWeight = [System.Windows.FontWeights]::SemiBold
        $tb.Foreground = $script:S.ChipFg
        $chip.Child = $tb
        [void]$panel.Children.Add($chip)
    }
    $issue = Get-SettingsValidation $n
    $errorText = Get-SC 'TimeError'
    $errorText.Text = ''
    $errorText.Visibility = 'Collapsed'
    if ($issue) { $errorText.Text = $issue.Message; $errorText.Visibility = 'Visible' }
    $names = @('日', '一', '二', '三', '四', '五', '六')
    $days = @(@(1, 2, 3, 4, 5, 6, 0) | Where-Object { @($n.WorkDays) -contains $_ } | ForEach-Object { $names[$_] })
    (Get-SC 'PreviewCount').Text = "每天 $($times.Count) 次"
    if ($issue) { (Get-SC 'PreviewSum').Text = $issue.Message }
    else { (Get-SC 'PreviewSum').Text = '每周' + ($days -join '、') + " · 每次休息 $($n.BreakMinutes) 分钟" }
    (Get-SC 'QuoteCount').Text = "$($n.Quotes.Count) 句 · 每行一句"
    (Get-SC 'TipCount').Text = "$($n.Tips.Count) 个动作 · 无视频时每 20 秒切换"
    $signature = Get-SettingsSignature $n
    $script:S.Dirty = ($null -ne $script:S.Snapshot -and $signature -ne $script:S.Snapshot)
    if ($signature -ne $script:S.LastSignature) {
        (Get-SC 'ErrText').Text = ''
        (Get-SC 'DiscardBar').Visibility = 'Collapsed'
        $script:S.StatusMessage = $null
    }
    $script:S.LastSignature = $signature
    (Get-SC 'BtnStart').Content = if (-not $script:ReminderRunning) { '启动提醒' } elseif ($script:S.Dirty) { '保存并收起' } else { '收起到托盘' }
    if ($script:S.Dirty) { (Get-SC 'StatusText').Text = '有未保存的修改' }
    elseif ($script:S.StatusMessage) { (Get-SC 'StatusText').Text = $script:S.StatusMessage }
    elseif ($script:ReminderRunning) { (Get-SC 'StatusText').Text = '提醒正在后台运行' }
    else { (Get-SC 'StatusText').Text = '启动后可在右下角托盘打开设置' }
}

function Update-MediaInfo {
    $wc = @(Get-MediaFiles $script:WallDir $script:ImgExts).Count
    $vc = @(Get-MediaFiles $script:VideoDir $script:VidExts).Count
    (Get-SC 'WallCount').Text = "$wc 张壁纸"
    (Get-SC 'VideoCount').Text = "$vc 个视频"
    if ($wc -gt 0) { (Get-SC 'WallInfo').Text = '每次休息会随机选一张图片，支持 JPG、PNG、BMP。' }
    else { (Get-SC 'WallInfo').Text = '还没有自定义壁纸。打开文件夹，放入喜欢的 JPG、PNG 或 BMP 图片即可。' }
    if ($vc -gt 0) { (Get-SC 'VideoInfo').Text = '每次休息随机播放一个视频；视频无法播放时会切换到动作提示。' }
    else { (Get-SC 'VideoInfo').Text = '还没有跟练视频。打开文件夹放入视频，下次休息就可以跟着练。' }
}

function Show-SettingsPage([string]$key) {
    foreach ($k in @('Time', 'Break', 'Text', 'Media')) {
        if ($k -eq $key) { (Get-SC ('Page' + $k)).Visibility = 'Visible' } else { (Get-SC ('Page' + $k)).Visibility = 'Collapsed' }
    }
    (Get-SC 'PageTitle').Text = $script:PageInfo[$key][0]
    (Get-SC 'PageSub').Text = $script:PageInfo[$key][1]
    if ($key -eq 'Media') { Update-MediaInfo }
}

function Save-SettingsDraft {
    $n = Read-SettingsForm
    $issue = Get-SettingsValidation $n
    if ($issue) {
        (Get-SC 'NavTime').IsChecked = $true
        Show-SettingsPage 'Time'
        (Get-SC 'ErrText').Text = $issue.Message
        $control = Get-SC $issue.Control
        $control.BringIntoView()
        [void]$control.Focus()
        return $false
    }
    $alreadySaved = -not $script:S.Dirty -and [IO.File]::Exists($script:ConfigPath) -and $script:ConfigLoaded
    if ($alreadySaved -and -not [IO.File]::Exists($script:LegacyStartupLnk)) { return $true }
    if (-not $alreadySaved) {
        if (-not (Save-Config $n)) {
            (Get-SC 'ErrText').Text = '保存失败，修改已保留。请检查程序文件夹是否可写，然后重试。'
            return $false
        }
        $script:C = $n
        $script:ConfigLoaded = $true
    }
    $want = [bool](Get-SC 'AutoStart').IsChecked
    $autoOk = $true
    if ($want -or (Test-Autostart)) { $autoOk = Set-Autostart $want }
    if ($script:ReminderRunning) {
        $script:SnoozeCount = 0
        $script:NextDue = Get-NextDue (Get-Date)
        Update-Tray
        (Get-SC 'NextDueText').Text = Format-Due $script:NextDue
    }
    if (-not $autoOk) {
        $script:S.Ready = $false
        (Get-SC 'AutoStart').IsChecked = Test-Autostart
        $script:S.Ready = $true
    }
    $script:S.Snapshot = Get-SettingsSignature
    Update-SettingsPreview
    $script:S.StatusMessage = if ($script:ReminderRunning) { '已保存 · 下次提醒 ' + (Format-Due $script:NextDue) } else { '已保存设置，可以启动提醒' }
    (Get-SC 'StatusText').Text = $script:S.StatusMessage
    (Get-SC 'ErrText').Text = ''
    if (-not $autoOk) { (Get-SC 'ErrText').Text = '提醒设置已保存，但开机启动未设置成功，可以每天手动打开程序。' }
    return $true
}

function Show-Settings {
    if ($script:S -and -not $script:InPreview) {
        if ($script:S.Win.WindowState -eq 'Minimized') { $script:S.Win.WindowState = 'Normal' }
        [void]$script:S.Win.Activate()
        return
    }
    if ($script:Busy) { $script:OpenSettingsRequested = $true; return }
    $script:Busy = $true
    try { Show-SettingsCore }
    catch {
        Write-Log ('设置窗口出错: ' + $_.Exception.Message)
        [System.Windows.Forms.MessageBox]::Show("设置窗口打开失败：`n" + $_.Exception.Message, $script:AppName) | Out-Null
    }
    finally { $script:Busy = $false; $script:S = $null }
    if (-not $script:ReminderRunning) { Stop-App }
}

function New-SettingsWindow {
    $w = New-XamlWindow $SettingsXaml
    Set-WindowIcon $w
    Enable-WindowGlass $w
    $w.ShowInTaskbar = -not $script:ReminderRunning
    $area = [System.Windows.SystemParameters]::WorkArea
    $w.Width = [Math]::Min(1040, $area.Width - 20)
    $w.Height = [Math]::Min(760, $area.Height - 20)
    $script:S = @{
        Win = $w; Ready = $false; Dirty = $false; Snapshot = $null; LastSignature = $null
        AllowClose = $false; StatusMessage = $null
        ChipBrush = $w.FindResource('ScheduleChip'); ChipFg = $w.FindResource('Primary')
        Step = @{
            Iv = @{ Min = 15; Max = 240; Step = 5; Val = 60; Zero = $null; Label = '提醒间隔' }
            Break = @{ Min = 1; Max = 30; Step = 1; Val = 5; Zero = $null; Label = '休息分钟数' }
            Warn = @{ Min = 0; Max = 300; Step = 15; Val = 60; Zero = '手动'; Label = '提醒倒计时秒数' }
            Idle = @{ Min = 0; Max = 60; Step = 5; Val = 5; Zero = '关闭'; Label = '离开电脑分钟数' }
        }
    }
    (Get-SC 'ScheduleDetails').Add_SizeChanged({
        param($sender, $e)
        $lunch = Get-SC 'LunchCard'
        $days = Get-SC 'DaysCard'
        $wide = $e.NewSize.Width -ge 705
        $span = if ($wide) { 1 } else { 2 }
        [System.Windows.Controls.Grid]::SetColumnSpan($lunch, $span)
        [System.Windows.Controls.Grid]::SetColumnSpan($days, $span)
        if ($wide) {
            [System.Windows.Controls.Grid]::SetRow($days, 0)
            [System.Windows.Controls.Grid]::SetColumn($days, 1)
            $lunch.Margin = [System.Windows.Thickness]::new(0, 0, 12, 12)
        } else {
            [System.Windows.Controls.Grid]::SetRow($days, 1)
            [System.Windows.Controls.Grid]::SetColumn($days, 0)
            $lunch.Margin = [System.Windows.Thickness]::new(0, 0, 0, 12)
        }
    })
    (Get-SC 'VerText').Text = '便携版  ' + $script:Version
    if ($script:ReminderRunning) {
        (Get-SC 'RuntimeLabel').Text = '下次提醒'
        (Get-SC 'NextDueText').Text = Format-Due $script:NextDue
    }
    if (-not $script:NativeOk) {
        (Get-SC 'HideShare').IsEnabled = $false
        (Get-SC 'HideShareDesc').Text = '当前电脑的安全策略不支持此功能。'
    }
    if (-not $script:CameraAvailable) {
        (Get-SC 'VerifyStanding').IsEnabled = $false
        (Get-SC 'StandModeRow').Visibility = 'Collapsed'
        (Get-SC 'StandSettingHelp').Text = '起身检测需要 Windows 10 1809 或更新版本，并使用便携 EXE。'
    }
    if (-not $script:OnlineQuotesAvailable) {
        (Get-SC 'OnlineQuotes').IsEnabled = $false
        (Get-SC 'OnlineQuoteHelp').Text = '联网语录组件不可用，当前使用本地语录。'
    }
    if (-not $script:OnlineTipsAvailable) {
        (Get-SC 'OnlineTips').IsEnabled = $false
        (Get-SC 'OnlineTipHelp').Text = '联网指引组件不可用，当前使用本地动作。'
    }
    $stepClick = {
        param($sender, $e)
        $parts = ([string]$sender.Tag).Split(':')
        $st = $script:S.Step[$parts[0]]
        $st.Val = [Math]::Max($st.Min, [Math]::Min($st.Max, [int]$st.Val + [int]$parts[1] * [int]$st.Step))
        Update-StepText $parts[0]
        Update-SettingsPreview
    }
    foreach ($k in @('Iv', 'Break', 'Warn', 'Idle')) {
        foreach ($sfx in @('Minus', 'Plus')) {
            $button = Get-SC ($k + $sfx)
            $button.Add_Click($stepClick)
            $label = $script:S.Step[$k].Label
            if ($sfx -eq 'Minus') { $label = '减少' + $label } else { $label = '增加' + $label }
            [System.Windows.Automation.AutomationProperties]::SetName($button, $label)
            $button.ToolTip = $label
        }
    }
    $refresh = { Update-SettingsPreview }
    foreach ($name in @('StartBox', 'EndBox', 'LunchStartBox', 'LunchEndBox', 'StandMode')) { (Get-SC $name).Add_SelectionChanged($refresh) }
    foreach ($name in @('LunchOn', 'HideShare', 'AutoStart', 'WinWall', 'Muted', 'OnlineQuotes', 'OnlineTips', 'VerifyStanding')) {
        (Get-SC $name).Add_Checked($refresh)
        (Get-SC $name).Add_Unchecked($refresh)
    }
    for ($i = 0; $i -le 6; $i++) { (Get-SC ('Day' + $i)).Add_Checked($refresh); (Get-SC ('Day' + $i)).Add_Unchecked($refresh) }
    (Get-SC 'QuotesBox').Add_TextChanged($refresh)
    (Get-SC 'TipsBox').Add_TextChanged($refresh)
    $preset = {
        param($sender, $e)
        $script:S.Step.Iv.Val = [int]$sender.Tag
        Update-StepText 'Iv'
        Update-SettingsPreview
    }
    foreach ($name in @('Preset25', 'Preset45', 'Preset60')) { (Get-SC $name).Add_Click($preset) }
    (Get-SC 'BtnWeekdays').Add_Click({
        $script:S.Ready = $false
        for ($i = 0; $i -le 6; $i++) { (Get-SC ('Day' + $i)).IsChecked = ($i -ge 1 -and $i -le 5) }
        $script:S.Ready = $true
        Update-SettingsPreview
    })
    (Get-SC 'BtnEveryday').Add_Click({
        $script:S.Ready = $false
        for ($i = 0; $i -le 6; $i++) { (Get-SC ('Day' + $i)).IsChecked = $true }
        $script:S.Ready = $true
        Update-SettingsPreview
    })
    $nav = { param($sender, $e) Show-SettingsPage ([string]$sender.Tag) }
    foreach ($name in @('NavTime', 'NavBreak', 'NavText', 'NavMedia')) { (Get-SC $name).Add_Checked($nav) }
    (Get-SC 'TitleBar').Add_MouseLeftButtonDown({ param($sender, $e) if ($e.ClickCount -eq 1) { try { $script:S.Win.DragMove() } catch {} } })
    $close = { $script:S.Win.Close() }
    (Get-SC 'BtnClose').Add_Click($close)
    (Get-SC 'BtnKeepEditing').Add_Click({ (Get-SC 'DiscardBar').Visibility = 'Collapsed' })
    (Get-SC 'BtnDiscard').Add_Click({ $script:S.AllowClose = $true; $script:S.Win.Close() })
    $w.Add_Closing({
        param($sender, $e)
        if ($script:S.Dirty -and -not $script:S.AllowClose) {
            $e.Cancel = $true
            (Get-SC 'DiscardBar').Visibility = 'Visible'
            [void](Get-SC 'BtnKeepEditing').Focus()
        }
    })
    (Get-SC 'BtnOpenWall').Add_Click({ Open-MediaFolder $script:WallDir })
    (Get-SC 'BtnOpenVideo').Add_Click({ Open-MediaFolder $script:VideoDir })
    $w.Add_Activated({ if ($script:S -and $script:S.Ready -and (Get-SC 'PageMedia').Visibility -eq 'Visible') { Update-MediaInfo } })
    (Get-SC 'BtnQuoteDefault').Add_Click({ (Get-SC 'QuotesBox').Text = ($script:DefaultQuotes -join "`r`n") })
    (Get-SC 'BtnTipDefault').Add_Click({ (Get-SC 'TipsBox').Text = ($script:DefaultTips -join "`r`n") })
    (Get-SC 'BtnDefault').Add_Click({
        Set-SettingsForm (New-DefaultConfig) $false
        (Get-SC 'StatusText').Text = '已填入默认设置，保存后生效'
    })
    (Get-SC 'BtnPreview').Add_Click({
        $old = $script:C
        $script:C = Read-SettingsForm
        $script:InPreview = $true
        try { [void](Show-Break 15) } finally { $script:C = $old; $script:InPreview = $false }
        Update-MediaInfo
    })
    (Get-SC 'BtnStart').Add_Click({
        if (-not (Save-SettingsDraft)) { return }
        if (-not $script:ReminderRunning) {
            Start-Reminders
            $script:S.Win.ShowInTaskbar = $false
            if ((Get-SC 'ErrText').Text) {
                $script:Tray.ShowBalloonTip(4000, '提醒已启动', (Get-SC 'ErrText').Text, [System.Windows.Forms.ToolTipIcon]::Info)
            }
        }
        $script:S.Win.Close()
    })
    $w.Add_KeyDown({
        param($sender, $e)
        if ($e.Key -eq [System.Windows.Input.Key]::S -and ($e.KeyboardDevice.Modifiers -band [System.Windows.Input.ModifierKeys]::Control)) {
            [void](Save-SettingsDraft)
            $e.Handled = $true
        } elseif ($e.Key -eq [System.Windows.Input.Key]::Escape) {
            if ((Get-SC 'DiscardBar').Visibility -eq 'Visible') { (Get-SC 'DiscardBar').Visibility = 'Collapsed' }
            else { $script:S.Win.Close() }
            $e.Handled = $true
        }
    })
    Set-SettingsForm $script:C (Test-Autostart)
    $script:S.Snapshot = Get-SettingsSignature
    Update-SettingsPreview
    Show-SettingsPage 'Time'
    $w.Add_ContentRendered({ param($sender, $e) [void]$sender.Activate(); [void](Get-SC 'NavTime').Focus() })
    return $w
}

function Show-SettingsCore {
    $w = New-SettingsWindow
    [void]$w.ShowDialog()
}

# =====================================================================
#  托盘图标与主调度
# =====================================================================

$script:ConfigLoaded = $false
$script:C = Load-Config
$script:SnoozeCount = 0
$script:Busy = $false
$script:InPreview = $false
$script:S = $null
$script:ReminderRunning = $false
$script:NextDue = $null
$script:OpenSettingsRequested = -not ($Background -or $script:TestMode)

$script:Tray = New-Object System.Windows.Forms.NotifyIcon
$script:Tray.Icon = $script:AppIcon

$menu = New-Object System.Windows.Forms.ContextMenuStrip
$menu.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9)
$script:MiNext = New-Object System.Windows.Forms.ToolStripMenuItem('下次提醒：--')
$script:MiNext.Enabled = $false
$miNow    = New-Object System.Windows.Forms.ToolStripMenuItem('现在就休息')
$miPause  = New-Object System.Windows.Forms.ToolStripMenuItem('暂停提醒 1 小时')
$miSet    = New-Object System.Windows.Forms.ToolStripMenuItem('设置…')
$miFolder = New-Object System.Windows.Forms.ToolStripMenuItem('打开程序文件夹')
$miExit   = New-Object System.Windows.Forms.ToolStripMenuItem('退出')
$miSet.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9, [System.Drawing.FontStyle]::Bold)
[void]$menu.Items.Add($script:MiNext)
[void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
[void]$menu.Items.Add($miNow)
[void]$menu.Items.Add($miPause)
[void]$menu.Items.Add($miSet)
[void]$menu.Items.Add($miFolder)
[void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
[void]$menu.Items.Add($miExit)
$script:Tray.ContextMenuStrip = $menu

function Update-Tray {
    if (-not $script:ReminderRunning) { return }
    $txt = Format-Due $script:NextDue
    $script:MiNext.Text = "下次提醒 $txt"
    $script:Tray.Text = "$($script:AppName) · 下次提醒 $txt"
    $script:Tray.Visible = $true
}

function Start-Reminders {
    $script:SnoozeCount = 0
    $script:NextDue = if ($script:TestMode) { (Get-Date).AddSeconds(5) } else { Get-NextDue (Get-Date) }
    $script:ReminderRunning = $true
    Update-Tray
}

function Stop-App {
    if ($script:S -and $script:S.Win.IsVisible) {
        $script:S.Win.Close()
        if ($script:S.Win.IsVisible) { return }
    }
    if ($script:B) { Close-AllBreakWindows }
    if ($script:W) { $script:W.Win.Close() }
    $script:MainTimer.Stop()
    $script:Tray.Visible = $false
    [System.Windows.Forms.Application]::ExitThread()
}

function Invoke-Break($quote = $null) {
    $completed = Show-Break -QuoteContext $quote
    $script:SnoozeCount = 0
    $script:NextDue = Get-NextDue ((Get-Date).AddMinutes(30))
    Update-Tray
    if ($script:TestMode) {
        [System.Windows.Forms.MessageBox]::Show('测试完成。正式使用请双击程序，在设置中点击「启动提醒」。', $script:AppName) | Out-Null
        Stop-App
        return
    }
    $title = if ($completed) { '休息时间已到' } else { '本次休息已结束' }
    $script:Tray.ShowBalloonTip(4000, $title, "下次提醒：$(Format-Due $script:NextDue)", [System.Windows.Forms.ToolTipIcon]::Info)
}

$miNow.Add_Click({
    if ($script:Busy) { return }
    $script:Busy = $true
    try { Invoke-Break } catch { Write-Log ('休息界面出错: ' + $_.Exception.Message) } finally { $script:Busy = $false }
})
$miPause.Add_Click({
    $script:SnoozeCount = 0
    $script:NextDue = (Get-Date).AddHours(1)
    Update-Tray
    $script:Tray.ShowBalloonTip(3000, '已暂停', "下次提醒：$(Format-Due $script:NextDue)", [System.Windows.Forms.ToolTipIcon]::Info)
})
$miSet.Add_Click({ Show-Settings })
$miFolder.Add_Click({ Start-Process explorer.exe ('"' + $AppDir + '"') })
$miExit.Add_Click({ Stop-App })
$script:Tray.Add_MouseDoubleClick({ Show-Settings })

$script:MainTimer = New-Object System.Windows.Forms.Timer
$script:MainTimer.Interval = 100
$script:MainTimer.Add_Tick({
    $script:MainTimer.Interval = 1000
    if ($script:SettingsSignal.WaitOne(0)) {
        if ($script:S -and -not $script:InPreview) { Show-Settings }
        else { $script:OpenSettingsRequested = $true }
    }
    if ($script:OpenSettingsRequested -and -not $script:Busy) {
        $script:OpenSettingsRequested = $false
        Show-Settings
        return
    }
    if ($script:Busy -or -not $script:ReminderRunning) { return }
    $now = Get-Date
    if ($now -lt $script:NextDue) { return }
    if (-not $script:TestMode) {
        $lateMin = ($now - $script:NextDue).TotalMinutes
        if ((-not (Test-WorkTime $now)) -or $lateMin -gt 15) {
            $script:SnoozeCount = 0
            $script:NextDue = Get-NextDue $now
            Update-Tray
            return
        }
        $idleMin = [int]$script:C.IdleSkipMinutes
        if ($idleMin -gt 0 -and (Get-IdleSeconds) -ge ($idleMin * 60)) {
            $script:SnoozeCount = 0
            $script:NextDue = Get-NextDue ($now.AddMinutes(30))
            Update-Tray
            return
        }
    }
    $script:Busy = $true
    try {
        $quote = New-QuoteContext $script:C
        $r = Show-Warning $quote
        if ($r -eq 'skip') {
            $script:SnoozeCount = 0
            $script:NextDue = Get-NextDue (Get-Date)
            Update-Tray
            $script:Tray.ShowBalloonTip(3000, '已跳过本次', "下次提醒：$(Format-Due $script:NextDue)", [System.Windows.Forms.ToolTipIcon]::Info)
        }
        elseif ($r -like 'snooze:*') {
            $m = [int]($r.Split(':')[1])
            $script:SnoozeCount++
            if ($script:TestMode) { $script:NextDue = (Get-Date).AddSeconds(10) }
            else                  { $script:NextDue = (Get-Date).AddMinutes($m) }
            Update-Tray
        } else {
            Invoke-Break $quote
        }
    } catch {
        Write-Log ('提醒出错: ' + $_.Exception.Message)
        $script:NextDue = Get-NextDue (Get-Date)
    } finally {
        $script:Busy = $false
    }
})

$script:Tray.BalloonTipIcon = [System.Windows.Forms.ToolTipIcon]::None
if ($Background -or $script:TestMode) { Start-Reminders }
$script:MainTimer.Start()
try { [System.Windows.Forms.Application]::Run() }
finally {
    $script:MainTimer.Stop()
    $script:MainTimer.Dispose()
    $script:Tray.Dispose()
    $menu.Dispose()
    $script:AppIcon.Dispose()
    if ($script:AppIconStream) { $script:AppIconStream.Dispose() }
    $script:SettingsSignal.Dispose()
    try { $script:Mutex.ReleaseMutex() } catch { }
    $script:Mutex.Dispose()
}
