param([string]$RenderPath = (Join-Path $PSScriptRoot '..\dist\preview'))
$ErrorActionPreference = 'Stop'

# Import definitions only. The tray and configuration are isolated from the user's app.
$appRoot = Split-Path -Parent $PSScriptRoot
$tokens = $null
$parseErrors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $appRoot 'CtrlAltChill.ps1'), [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count) { throw ($parseErrors | Out-String) }
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms, System.Drawing
foreach ($node in $ast.EndBlock.Statements) {
    if ($node -is [System.Management.Automation.Language.FunctionDefinitionAst]) { . ([scriptblock]::Create($node.Extent.Text)) }
}
$script:UiDir = Join-Path $appRoot 'ui'
$imports = @('$script:AppName', '$script:Version', '$script:DefaultQuotes', '$script:DefaultTips', '$script:ImgExts', '$script:VidExts', '$script:ThemeXaml', '$WarnXaml', '$BreakXaml', '$SettingsXaml', '$script:PageInfo')
foreach ($node in $ast.EndBlock.Statements) {
    if ($node -is [System.Management.Automation.Language.AssignmentStatementAst] -and $imports -contains $node.Left.Extent.Text) {
        . ([scriptblock]::Create($node.Extent.Text))
    }
}
$runtimeDir = Join-Path ([IO.Path]::GetTempPath()) ('CtrlAltChill-UiTest-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($runtimeDir)
[void][IO.Directory]::CreateDirectory($RenderPath)
$script:ConfigPath = Join-Path $runtimeDir 'config.json'
$script:LogPath = Join-Path $runtimeDir 'test.log'
$script:StartupLnk = Join-Path $runtimeDir 'MY Reminder.lnk'
$script:LegacyStartupLnk = Join-Path $runtimeDir 'Ctrl-Alt-Chill.lnk'
$script:WallDir = Join-Path $runtimeDir 'wallpapers'
$script:VideoDir = Join-Path $runtimeDir 'videos'
$script:NativeOk = $false
$script:CameraAvailable = $true
$script:OnlineQuotesAvailable = $true
$script:OnlineTipsAvailable = $true
$script:TestMode = $false
$script:ConfigLoaded = $false
$script:ReminderRunning = $false
$script:C = New-DefaultConfig
$script:C.HideWhenSharing = $false
$script:SnoozeCount = 0
$script:NextDue = $null
$script:Tray = [pscustomobject]@{ Text = ''; Visible = $false }
$script:MiNext = [pscustomobject]@{ Text = '' }
$script:Passed = 0

function Assert-Ui([bool]$Condition, [string]$Name) {
    if (-not $Condition) { throw "FAIL: $Name" }
    $script:Passed++
    Write-Output "PASS: $Name"
}
function Invoke-TestButton([string]$Name) {
    $eventArgs = New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Button]::ClickEvent)
    (Get-SC $Name).RaiseEvent($eventArgs)
}
function Export-UiImage($Window, [int]$Width, [int]$Height, [string]$Name) {
    $Window.Width = $Width
    $Window.Height = $Height
    $content = $Window.Content
    $content.Measure((New-Object System.Windows.Size($Width, $Height)))
    $content.Arrange((New-Object System.Windows.Rect(0, 0, $Width, $Height)))
    $content.UpdateLayout()
    $bitmap = New-Object System.Windows.Media.Imaging.RenderTargetBitmap($Width, $Height, 96, 96, [System.Windows.Media.PixelFormats]::Pbgra32)
    $bitmap.Render($content)
    $encoder = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
    $encoder.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
    $file = [IO.File]::Create((Join-Path $RenderPath $Name))
    try { $encoder.Save($file) } finally { $file.Dispose() }
}

$w = New-SettingsWindow
Assert-Ui ($null -ne $w) 'Settings XAML loads in Windows PowerShell 5.1'
Assert-Ui ($w.Title -ceq 'MY Reminder 设置' -and (Get-SC 'AppNameText').Text -ceq 'MY Reminder' -and
    $w.FindResource('AppIcon') -is [System.Windows.Media.DrawingImage]) 'Settings display the exact new brand and fish artwork'
Assert-Ui ((Get-SC 'PreviewPanel').Children.Count -eq 6) 'Default schedule shows six reminders, excluding lunch'
Assert-Ui (-not $script:S.Dirty -and -not $script:ReminderRunning -and -not $script:Tray.Visible -and $null -eq $script:NextDue) 'Opening configuration does not start reminders or register the tray'
Assert-Ui ($w.ShowInTaskbar -and (Get-SC 'BtnStart').IsEnabled) 'Initial window exposes the start action'
Assert-Ui (((Get-SC 'DeskMotto').Text -replace '\s', '') -eq '工作是老板的，身体是自己的。') 'The original office motto remains on the settings rail'
Assert-Ui ((Get-SC 'OnlineQuotes').IsChecked -and (Get-SC 'VerifyStanding').IsChecked) 'Fresh settings enable online quotes and camera rise detection by default'
Assert-Ui ((Get-SC 'OnlineTips').IsChecked -and (Get-SC 'StandMode').SelectedValue -eq 'Desk') 'Online activity guidance is on and desk framing is the default'
foreach ($page in @('Time', 'Break', 'Text', 'Media')) {
    (Get-SC ('Nav' + $page)).IsChecked = $true
    Show-SettingsPage $page
    Assert-Ui ((Get-SC ('Page' + $page)).Visibility -eq 'Visible') "$page navigation opens the selected page"
    Export-UiImage $w 1040 760 ('settings-' + $page.ToLower() + '.png')
    if ($page -eq 'Time') {
        Assert-Ui ([System.Windows.Controls.Grid]::GetColumn((Get-SC 'DaysCard')) -eq 1) 'Wide schedule places lunch and workdays side by side'
    }
}
(Get-SC 'StandMode').SelectedValue = 'FullBody'
(Get-SC 'OnlineTips').IsChecked = $false
(Get-SC 'VerifyStanding').IsChecked = $false
Assert-Ui ((Read-SettingsForm).StandMode -eq 'FullBody' -and -not (Read-SettingsForm).UseOnlineTips -and $script:S.Dirty) 'Framing and online guidance choices are editable draft settings'
Show-SettingsPage 'Time'
(Get-SC 'NavTime').IsChecked = $true
Export-UiImage $w 820 600 'settings-compact.png'
Assert-Ui ([System.Windows.Controls.Grid]::GetRow((Get-SC 'DaysCard')) -eq 1) 'Compact schedule stacks the two cards'

Invoke-TestButton 'Preset25'
Assert-Ui ((Read-SettingsForm).IntervalMinutes -eq 25 -and $script:C.IntervalMinutes -eq 60) 'Preset updates the draft without changing the active schedule'
Assert-Ui ($script:S.Dirty -and (Get-SC 'BtnStart').IsEnabled) 'The draft shows unsaved state and retains the start action'
$originalBreak = $ast.EndBlock.Statements | Where-Object { $_ -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $_.Name -eq 'Show-Break' }
function Show-Break([int]$Seconds) { $script:PreviewInterval = $script:C.IntervalMinutes; $script:PreviewSeconds = $Seconds }
Invoke-TestButton 'BtnPreview'
Assert-Ui ($script:PreviewInterval -eq 25 -and $script:PreviewSeconds -eq 15 -and $script:C.IntervalMinutes -eq 60) 'Preview uses the draft and restores the active configuration'
. ([scriptblock]::Create($originalBreak.Extent.Text))
Invoke-TestButton 'IvMinus'
Invoke-TestButton 'IvMinus'
Assert-Ui ($script:S.Step.Iv.Val -eq 15 -and -not (Get-SC 'IvMinus').IsEnabled) 'Stepper stops at its minimum and disables the unavailable action'
foreach ($key in @('Iv', 'Break', 'Warn', 'Idle')) {
    foreach ($suffix in @('Minus', 'Plus')) {
        $button = Get-SC ($key + $suffix)
        Assert-Ui ($button.Focusable -and [System.Windows.Automation.AutomationProperties]::GetName($button).Length -gt 0) "$key$suffix supports keyboard focus and has an accessible name"
    }
}
Invoke-TestButton 'BtnEveryday'
Assert-Ui ((Read-SettingsForm).WorkDays.Count -eq 7) 'Everyday shortcut selects all seven days'
Invoke-TestButton 'BtnWeekdays'
Assert-Ui ((Read-SettingsForm).WorkDays.Count -eq 5 -and (Read-SettingsForm).WorkDays -notcontains 0) 'Weekday shortcut excludes the weekend'
(Get-SC 'EndBox').SelectedItem = '09:00'
Invoke-TestButton 'BtnStart'
Assert-Ui ((Get-SC 'TimeError').Visibility -eq 'Visible' -and -not $script:ReminderRunning -and -not $script:Tray.Visible) 'Invalid times show an inline error and block starting'
Assert-Ui (-not (Test-Path $script:ConfigPath) -and $script:C.WorkEnd -eq '18:00') 'Invalid drafts leave disk and active settings untouched'
Export-UiImage $w 1040 760 'settings-validation.png'
(Get-SC 'EndBox').SelectedItem = '18:00'
Invoke-TestButton 'Preset45'
$goodConfigPath = $script:ConfigPath
$script:ConfigPath = Join-Path $runtimeDir 'missing-folder\config.json'
Invoke-TestButton 'BtnStart'
Assert-Ui (-not $script:ReminderRunning -and -not $script:Tray.Visible) 'A failed write leaves reminders stopped'
Assert-Ui ($script:S.Dirty -and $script:C.IntervalMinutes -eq 60 -and (Get-SC 'ErrText').Text.Length -gt 0) 'A failed write keeps the draft and original active settings, with a visible error'
Export-UiImage $w 1040 760 'settings-save-error.png'
$script:ConfigPath = $goodConfigPath
$w.Close()
Assert-Ui ((Get-SC 'DiscardBar').Visibility -eq 'Visible') 'Closing a dirty window offers to keep editing or discard'
Export-UiImage $w 1040 760 'settings-unsaved.png'
Invoke-TestButton 'BtnKeepEditing'
Assert-Ui ((Get-SC 'DiscardBar').Visibility -eq 'Collapsed' -and $script:S.Dirty) 'Keep editing preserves the draft'
Assert-Ui (Save-SettingsDraft) 'Valid settings can be saved'
$stored = [IO.File]::ReadAllText($script:ConfigPath) | ConvertFrom-Json
Assert-Ui (-not $script:S.Dirty -and $script:C.IntervalMinutes -eq 45 -and $stored.IntervalMinutes -eq 45) 'Successful saving updates disk, active settings and clean state together'
Assert-Ui ($stored.StandMode -eq 'FullBody' -and -not $stored.UseOnlineTips -and -not $stored.VerifyStanding) 'Saving retains the chosen framing and the independent online and camera switches'
Assert-Ui ((Get-SC 'StatusText').Text -like '*可以启动*' -and -not $script:ReminderRunning) 'Saving by itself keeps reminders stopped'
Export-UiImage $w 1040 760 'settings-saved.png'
Invoke-TestButton 'Preset25'
Invoke-TestButton 'BtnStart'
Assert-Ui ($script:ReminderRunning -and $script:Tray.Visible -and $script:NextDue -gt (Get-Date)) 'Start enables the tray and schedules the first reminder'
Assert-Ui ($script:Tray.Text -clike 'MY Reminder · 下次提醒*') 'The tray uses the new name'
Assert-Ui (-not $w.ShowInTaskbar) 'Start removes the application window from the taskbar'
Assert-Ui ((Load-Config).IntervalMinutes -eq 25) 'Start atomically replaces the existing settings and the portable app can read them back'
$script:ConfigPath = Join-Path $runtimeDir 'legacy-config.json'
[IO.File]::WriteAllText($script:ConfigPath, '{"VerifyStanding":false,"Tips":["自定义动作"],"Quotes":["自定义语录"]}')
$oldConfig = Load-Config
Assert-Ui ($oldConfig.StandMode -eq 'Desk' -and $oldConfig.UseOnlineTips -and -not $oldConfig.VerifyStanding -and
    $oldConfig.Tips[0] -eq '自定义动作' -and $oldConfig.Quotes[0] -eq '自定义语录') 'Older configurations gain the new defaults and keep their camera and custom content'
[IO.File]::WriteAllText($script:ConfigPath, '{"Tips":["自定义动作"]}')
Assert-Ui ((Load-Config).VerifyStanding) 'A configuration without an existing camera choice picks up the new default'
$script:ConfigPath = $goodConfigPath
$w = New-SettingsWindow
Assert-Ui (-not $w.ShowInTaskbar -and (Get-SC 'BtnStart').Content -eq '收起到托盘') 'Reopened settings remain tray-only and show the return action'
Export-UiImage $w 1040 760 'settings-running.png'
$rail = Get-SC 'Side'
$mottoY = (Get-SC 'DeskMotto').TransformToAncestor($rail).Transform([System.Windows.Point]::new(0,0)).Y
$dueY = (Get-SC 'NextDueText').TransformToAncestor($rail).Transform([System.Windows.Point]::new(0,0)).Y
Assert-Ui ($mottoY -lt $dueY -and (Get-SC 'RuntimeLabel').Text -eq '下次提醒') 'The original motto sits just above the next reminder time'
$w.Close()

$warning = New-XamlWindow $WarnXaml
Assert-Ui ($warning.Title -ceq 'MY Reminder · 休息提醒') 'The warning window uses the new name'
$warning.FindName('Quote').Text = '起来走两步，Excel 不会跑，Bug 也不会。'
$warning.FindName('Msg').Text = '离开椅子，给肩颈和眼睛放个小假。忙的时候可以推迟或跳过。'
$warning.FindName('Countdown').Text = '60 秒后开始休息'
$warning.FindName('BreakDuration').Text = '休息 5 分钟'
$warning.FindName('WarningProgress').Maximum = 60
$warning.FindName('WarningProgress').Value = 45
$warning.FindName('Info').Text = '忙的时候可以推迟 · 按 Esc 跳过本次'
foreach ($label in @('推迟 10 分钟', '推迟 30 分钟', '跳过本次')) {
    $button = New-Object System.Windows.Controls.Button
    $button.Content = $label
    $button.Style = $warning.FindResource('Btn')
    $button.Margin = New-Object System.Windows.Thickness(0, 0, 6, 0)
    [void]$warning.FindName('Buttons').Children.Add($button)
}
Export-UiImage $warning 572 405 'warning.png'
Assert-Ui ($null -ne $warning.FindName('BtnDismiss') -and -not $warning.ShowInTaskbar) 'Reminder has a skip control and stays out of the taskbar'
$quoteView = @{ Text = '工作是老板的，身体是自己的。'; Source = ''; SourceUrl = ''; Request = $null }
Update-QuoteView $warning $quoteView
Assert-Ui ($warning.FindName('QuoteAttribution').Visibility -eq 'Collapsed') 'Local fallback is displayed without an online source label'
$quoteView.Request = @{ IsCompleted = $true; Status = 'RanToCompletion'; Result = @{
    Text = '工作之外的时间，留给自己好好休息。'; Source = 'example.com'; SourceUrl = 'https://example.com/work-break'
} }
Update-QuoteView $warning $quoteView
Assert-Ui ($warning.FindName('Quote').Text -eq $quoteView.Text -and
    $warning.FindName('QuoteAttribution').Text -eq 'example.com' -and
    $warning.FindName('QuoteAttribution').ToolTip -eq 'https://example.com/work-break') 'Online snippets show the source and retain the original page URL'
$warning.Close()
$break = New-XamlWindow $BreakXaml
Assert-Ui ($break.Title -ceq 'MY Reminder · 休息中') 'The break window uses the new name'
$break.FindName('Bg').Fill = New-BackgroundBrush ''
$break.FindName('Quote').Text = '工作是老板的，身体是自己的。'
$break.FindName('Countdown').Text = '04:32'
$break.FindName('Tip').Text = '站起来，双脚与肩同宽，慢慢做几次深呼吸。'
$break.FindName('BreakProgress').Maximum = 300
$break.FindName('BreakProgress').Value = 272
Export-UiImage $break 1440 900 'break.png'
Assert-Ui ($null -ne $break.FindName('BtnNextTip')) 'Break window exposes a next-exercise action'
$camera = [pscustomobject]@{ State = 'StandUp'; Released = $false }
$camera | Add-Member ScriptMethod Stop { $this.Released = $true }
$breakState = @{
    Main = $break; Camera = $camera; CameraStatus = ''; WaitingForStand = $true; HasVideo = $false; Preview = $false; Clock = $null
    DeskMode = $true; Tip = $break.FindName('Tip'); Tips = @('看远处。', '走一走。'); TipIdx = 0; TipsOnline = $false
    UseOnlineTips = $false; TipRequest = $null; NextTipAt = 20
}
$break.FindName('ModeLabel').Text = '起身确认'
$break.FindName('RestBody').Visibility = 'Collapsed'
$break.FindName('StandPanel').Visibility = 'Visible'
$break.FindName('BtnNextTip').Visibility = 'Collapsed'
$break.FindName('BtnSkipVerification').Visibility = 'Visible'
$break.FindName('BreakHint').Text = '画面不保存或上传 · 按 Esc 可结束本次休息'
Update-StandingCheck $breakState
Assert-Ui ($null -eq $breakState.Clock -and $break.FindName('StandTitle').Text -like '*参照*请起身*' -and $break.FindName('StandHelp').Text -like '*接水*') 'Desk mode signals when to rise and lets the user immediately go get water'
$break.FindName('Quote').Text = '放慢一点，看看窗外的光。'
Export-UiImage $break 1440 900 'break-stand-check.png'
$camera.State = 'FrameBody'
Update-StandingCheck $breakState
Assert-Ui ($null -eq $breakState.Clock -and $break.FindName('StandTitle').Text -like '*坐回镜头前*') 'Losing the person before a rise asks them to sit in view without starting the timer'
$camera.State = 'Rising'
Update-StandingCheck $breakState
Assert-Ui ($null -eq $breakState.Clock -and $break.FindName('StandHelp').Text -like '*直接走动*') 'Desk mode detects motion without asking the user to hold the standing pose'
$camera.State = 'Blocked'
Update-StandingCheck $breakState
Assert-Ui ($null -eq $breakState.Clock -and $break.FindName('StandTitle').Text -eq '本次未确认起身' -and $break.FindName('BtnSkipVerification').Visibility -eq 'Visible') 'Blocked camera access offers a manual path and never reports success'
$camera.State = 'Confirmed'
Update-StandingCheck $breakState
Assert-Ui ($camera.Released -and $breakState.Clock.IsRunning -and $break.FindName('RestBody').Visibility -eq 'Visible') 'Confirmed standing releases the camera and starts rest'
Show-BreakTip $breakState
$breakState.TipRequest = @{ IsCompleted = $true; Status = 'RanToCompletion'; Result = @() }
Update-OnlineBreakTips $breakState
Assert-Ui ($breakState.Tip.Text -eq '看远处。' -and $break.FindName('TipAttribution').Visibility -eq 'Collapsed') 'An offline response preserves the local activity without showing a source'
$script:LastOnlineTip = '轻轻抬肩，再慢慢放下，松一松肩膀。'
$breakState.TipRequest = @{
    IsCompleted = $true; Status = 'RanToCompletion'; Result = @(
        @{ Text = $script:LastOnlineTip; Source = '美国 NIH' }
        @{ Text = '把目光从屏幕移开，看看窗外或室内远处。'; Source = '英国 HSE' }
    )
}
Update-OnlineBreakTips $breakState
Assert-Ui ($breakState.Tip.Text -like '*窗外*' -and $break.FindName('TipAttribution').Text -eq '资料 · 英国 HSE' -and $breakState.Clock.IsRunning) 'Online guidance shows its source, avoids the previous prompt and keeps rest running'
Export-UiImage $break 1440 900 'break-online.png'
Move-BreakTip $breakState
Assert-Ui ($breakState.Tip.Text -like '*肩膀*' -and $break.FindName('TipAttribution').Text -eq '资料 · 美国 NIH') 'Changing activity also changes the visible source'
$break.Close()

# Startup shortcuts are fixtures under the temporary test directory.
$AppDir = $runtimeDir
$script:PortableExe = Join-Path $runtimeDir 'MY Reminder.exe'
$shell = New-Object -ComObject WScript.Shell
$legacy = $shell.CreateShortcut($script:LegacyStartupLnk)
$legacy.TargetPath = Join-Path $runtimeDir 'Ctrl-Alt-Chill.exe'
$legacy.Save()
$w = New-SettingsWindow
Assert-Ui ((Get-SC 'AutoStart').IsChecked -and -not $script:S.Dirty) 'The upgrade recognizes an already-enabled legacy startup shortcut'
Assert-Ui (Save-SettingsDraft) 'Saving with startup turned on migrates the old shortcut'
$shortcut = $shell.CreateShortcut($script:StartupLnk)
Assert-Ui ([IO.File]::Exists($script:StartupLnk) -and -not [IO.File]::Exists($script:LegacyStartupLnk) -and
    $shortcut.TargetPath -eq $script:PortableExe -and $shortcut.Arguments -eq '-Background' -and
    $shortcut.Description -ceq 'MY Reminder') 'The renamed shortcut targets the new executable'
$w.Close()

$script:CameraAvailable = $false
$script:C = New-DefaultConfig
$w = New-SettingsWindow
Assert-Ui (-not (Get-SC 'VerifyStanding').IsEnabled -and -not (Get-SC 'VerifyStanding').IsChecked -and
    (Read-SettingsForm).VerifyStanding) 'An unsupported camera UI retains the preference for a supported environment'
$w.Close()
Write-Output "UI smoke tests passed: $script:Passed. Images: $RenderPath"
