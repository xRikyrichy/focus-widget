<#
  Focus Widget 2.2 — focus timer, tasks, notes, weather, crypto and a media player
  for the Windows desktop. Style: gradient glass + liquid metal. English UI only.

  INSTALL / RUN
    Right-click the file -> "Run with PowerShell"   (Windows 11: Show more options -> Run with PowerShell)
    or paste into PowerShell:
      powershell -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\Downloads\FocusWidget.ps1"
    The script copies itself to %LOCALAPPDATA%\FocusWidget, adds "Focus Widget" to the Start menu
    and opens the widget. Running this file again restarts / updates the widget.

  CONTROLS
    Drag by any empty area.             Space — start / pause.        Scroll on the timer — change time.
    Click a task — make it current.     Capsule button — mini mode (double-click the capsule to expand).
    Tray icon — show / hide, new sticky note, quit.
    Gear — durations, weather, crypto, media player, sounds, launch with Windows.

  Data sources: Open-Meteo.com (weather), Binance / CoinGecko (crypto).
  Data: %LOCALAPPDATA%\FocusWidget\data.json      Errors: %LOCALAPPDATA%\FocusWidget\error.log
#>
param([switch]$Hidden)

$AppDir     = Join-Path $env:LOCALAPPDATA 'FocusWidget'
$Target     = Join-Path $AppDir 'FocusWidget.ps1'
$VbsPath    = Join-Path $AppDir 'FocusWidget.vbs'
$IcoPath    = Join-Path $AppDir 'FocusWidget.ico'
$DataFile   = Join-Path $AppDir 'data.json'
$WxCache    = Join-Path $AppDir 'weather.json'
$NativeDll  = Join-Path $AppDir 'FocusWidgetNative.v3.dll'
$LogFile    = Join-Path $AppDir 'error.log'
$PsExe      = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
$StartupLnk = Join-Path ([Environment]::GetFolderPath('Startup')) 'Focus Widget.lnk'
$MenuLnk    = Join-Path ([Environment]::GetFolderPath('Programs')) 'Focus Widget.lnk'
$MutexName  = 'Local\FocusWidget.Single'
$ShowName   = 'Local\FocusWidget.Show'
$QuitName   = 'Local\FocusWidget.Quit'

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml, System.Windows.Forms, System.Drawing

# remember the user's real regional settings (units, 12/24 h clock) before switching the UI to English
$SysCulture = [System.Globalization.CultureInfo]::CurrentCulture

# English everywhere: system menus, error messages and formatting must not follow the Windows display language
try {
  $EnCulture = [System.Globalization.CultureInfo]::GetCultureInfo('en-US')
  [System.Threading.Thread]::CurrentThread.CurrentCulture = $EnCulture
  [System.Threading.Thread]::CurrentThread.CurrentUICulture = $EnCulture
  [System.Globalization.CultureInfo]::DefaultThreadCurrentCulture = $EnCulture
  [System.Globalization.CultureInfo]::DefaultThreadCurrentUICulture = $EnCulture
} catch {}

# ───────────────────────────── shared helpers ─────────────────────────────

function Write-Log($err) {
  try {
    if (-not (Test-Path -LiteralPath $AppDir)) { New-Item -ItemType Directory -Force -Path $AppDir | Out-Null }
    Add-Content -LiteralPath $LogFile -Encoding UTF8 -Value ('[{0}] {1}' -f (Get-Date -Format 's'), ($err | Out-String).Trim())
  } catch {}
}

function Show-Fatal([string]$msg) {
  Write-Log $msg
  try {
    $fx = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Focus Widget" Width="480" SizeToContent="Height" ResizeMode="NoResize"
        WindowStartupLocation="CenterScreen" Language="en-US" FontFamily="Segoe UI" Topmost="True">
  <StackPanel Margin="20">
    <TextBlock Text="Focus Widget failed to start" FontSize="16" FontWeight="SemiBold"/>
    <TextBox x:Name="Msg" IsReadOnly="True" TextWrapping="Wrap" MaxHeight="280" VerticalScrollBarVisibility="Auto"
             Margin="0,12,0,14" Padding="6" ContextMenuService.IsEnabled="False"/>
    <Button x:Name="CloseErr" Content="Close" HorizontalAlignment="Right" Padding="20,5" IsDefault="True" IsCancel="True"/>
  </StackPanel>
</Window>
'@
    $fw = [System.Windows.Markup.XamlReader]::Parse($fx)
    $fw.FindName('Msg').Text = "$msg`r`n`r`nLog file: $LogFile"
    $fw.FindName('CloseErr').Add_Click({ [System.Windows.Window]::GetWindow($this).Close() })
    [void]$fw.ShowDialog()
  } catch {
    [void][System.Windows.Forms.MessageBox]::Show("Focus Widget failed to start:`n`n$msg`n`nLog: $LogFile", 'Focus Widget')
  }
}

function New-AppBitmap([int]$size) {
  $bmp = New-Object System.Drawing.Bitmap $size, $size
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
  $g.Clear([System.Drawing.Color]::Transparent)
  $pad = [single]($size * 0.04)
  $d = [single]($size - 2 * $pad)
  $rect = New-Object System.Drawing.RectangleF $pad, $pad, $d, $d
  $c1 = [System.Drawing.Color]::FromArgb(255, 123, 92, 255)
  $c2 = [System.Drawing.Color]::FromArgb(255, 30, 200, 255)
  $lg = New-Object System.Drawing.Drawing2D.LinearGradientBrush -ArgumentList $rect, $c1, $c2, ([single]45)
  $g.FillEllipse($lg, $rect)
  $pw = [single]([math]::Max(2.0, $size * 0.1))
  $pen = New-Object System.Drawing.Pen -ArgumentList ([System.Drawing.Color]::FromArgb(240, 255, 255, 255)), $pw
  $pen.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
  $pen.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
  $inset = [single]($size * 0.27)
  $side = [single]($size - 2 * $inset)
  $r2 = New-Object System.Drawing.RectangleF $inset, $inset, $side, $side
  $g.DrawArc($pen, $r2, [single](-90), [single]270)
  $lg.Dispose(); $pen.Dispose(); $g.Dispose()
  return $bmp
}

function Save-Ico([string]$path) {
  # ICO file with an embedded PNG (Windows Vista+), used for shortcuts
  $bmp = New-AppBitmap 256
  $ms = New-Object System.IO.MemoryStream
  $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
  $png = $ms.ToArray()
  $ms.Dispose(); $bmp.Dispose()
  $fs = [System.IO.File]::Create($path)
  $bw = New-Object System.IO.BinaryWriter $fs
  $bw.Write([uint16]0); $bw.Write([uint16]1); $bw.Write([uint16]1)
  $bw.Write([byte]0); $bw.Write([byte]0); $bw.Write([byte]0); $bw.Write([byte]0)
  $bw.Write([uint16]1); $bw.Write([uint16]32)
  $bw.Write([uint32]$png.Length); $bw.Write([uint32]22)
  $bw.Write($png)
  $bw.Close()
}

function Write-Launcher {
  # a tiny VBS wrapper starts PowerShell fully hidden (no console flash)
  $line = 'sh.Run """{0}"" -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File ""{1}"" -Hidden", 0, False' -f $PsExe, $Target
  $vbs = 'Set sh = CreateObject("WScript.Shell")' + "`r`n" + $line + "`r`n"
  [System.IO.File]::WriteAllText($VbsPath, $vbs, [System.Text.Encoding]::Unicode)
}

function New-Shortcut([string]$lnk) {
  $ws = New-Object -ComObject WScript.Shell
  $s = $ws.CreateShortcut($lnk)
  $wscript = Join-Path $env:WINDIR 'System32\wscript.exe'
  if ((Test-Path -LiteralPath $wscript) -and (Test-Path -LiteralPath $VbsPath)) {
    $s.TargetPath = $wscript
    $s.Arguments = '"' + $VbsPath + '"'
  } else {
    $s.TargetPath = $PsExe
    $s.Arguments = '-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "' + $Target + '" -Hidden'
    $s.WindowStyle = 7
  }
  $s.WorkingDirectory = $AppDir
  $s.Description = 'Focus Widget — timer, tasks, notes and weather'
  if (Test-Path -LiteralPath $IcoPath) { $s.IconLocation = $IcoPath + ',0' }
  $s.Save()
  [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($ws)
}

function Test-Startup { Test-Path -LiteralPath $StartupLnk }

function Set-Startup([bool]$on) {
  try {
    if ($on) { New-Shortcut $StartupLnk }
    elseif (Test-Startup) { Remove-Item -LiteralPath $StartupLnk -Force }
  } catch { Write-Log $_ }
}

# ───────────────────── installer mode (normal run) ─────────────────────

if (-not $Hidden) {
  try {
    New-Item -ItemType Directory -Force -Path $AppDir | Out-Null

    # if the widget is already running, ask it to close (so the file can be updated)
    $m = $null
    if ([System.Threading.Mutex]::TryOpenExisting($MutexName, [ref]$m)) {
      $m.Dispose()
      try { $q = [System.Threading.EventWaitHandle]::OpenExisting($QuitName); [void]$q.Set(); $q.Dispose() } catch {}
      for ($i = 0; $i -lt 30; $i++) {
        Start-Sleep -Milliseconds 150
        $m = $null
        if (-not [System.Threading.Mutex]::TryOpenExisting($MutexName, [ref]$m)) { break }
        $m.Dispose()
      }
    }

    if ($PSCommandPath -and ($PSCommandPath -ne $Target)) {
      Copy-Item -LiteralPath $PSCommandPath -Destination $Target -Force
    }
    # files from older versions (generated ambient sounds, old helper DLL) are no longer used
    foreach ($old in @((Join-Path $AppDir 'sounds'), (Join-Path $AppDir 'FocusWidgetNative.v2.dll'))) {
      if (Test-Path -LiteralPath $old) { Remove-Item -LiteralPath $old -Recurse -Force -ErrorAction SilentlyContinue }
    }
    Unblock-File -LiteralPath $Target -ErrorAction SilentlyContinue
    try { Save-Ico $IcoPath } catch { Write-Log $_ }
    Write-Launcher
    try { New-Shortcut $MenuLnk } catch { Write-Log $_ }
    if (Test-Startup) { Set-Startup $true }

    Start-Process -FilePath $PsExe -WindowStyle Hidden -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "{0}" -Hidden' -f $Target)
  } catch {
    Show-Fatal $_.Exception.Message
  }
  exit
}

# ─────────────────────────── widget mode (-Hidden) ───────────────────────────

$createdNew = $false
$script:Mutex = New-Object System.Threading.Mutex($true, $MutexName, [ref]$createdNew)
$showEvt = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::AutoReset, $ShowName)
if (-not $createdNew) { [void]$showEvt.Set(); exit }   # already running — just bring it up
$quitEvt = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::AutoReset, $QuitName)

try { [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12 } catch {}

# ───────────── native helper (C#): system volume ─────────────

$NativeCs = @'
using System;
using System.Runtime.InteropServices;

namespace FocusWidgetNative
{
    [Guid("5CDF2C82-841E-4546-9722-0CF74078229A"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioEndpointVolume
    {
        int f(); int g(); int h(); int i();
        int SetMasterVolumeLevelScalar(float fLevel, Guid pguidEventContext);
        int j();
        int GetMasterVolumeLevelScalar(out float pfLevel);
        int k(); int l(); int m(); int n();
        int SetMute([MarshalAs(UnmanagedType.Bool)] bool bMute, Guid pguidEventContext);
        int GetMute(out bool pbMute);
    }

    [Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDevice
    {
        int Activate(ref Guid id, int clsCtx, int activationParams, out IAudioEndpointVolume aev);
    }

    [Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDeviceEnumerator
    {
        int f();
        int GetDefaultAudioEndpoint(int dataFlow, int role, out IMMDevice endpoint);
    }

    [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")]
    class MMDeviceEnumeratorComObject { }

    public static class Audio
    {
        static IAudioEndpointVolume Vol()
        {
            var enumerator = new MMDeviceEnumeratorComObject() as IMMDeviceEnumerator;
            IMMDevice dev = null;
            Marshal.ThrowExceptionForHR(enumerator.GetDefaultAudioEndpoint(0, 1, out dev));
            IAudioEndpointVolume epv = null;
            var epvid = typeof(IAudioEndpointVolume).GUID;
            Marshal.ThrowExceptionForHR(dev.Activate(ref epvid, 23, 0, out epv));
            return epv;
        }
        public static float GetVolume() { float v = -1; Marshal.ThrowExceptionForHR(Vol().GetMasterVolumeLevelScalar(out v)); return v; }
        public static void SetVolume(float v)
        {
            if (v < 0) v = 0; if (v > 1) v = 1;
            Marshal.ThrowExceptionForHR(Vol().SetMasterVolumeLevelScalar(v, Guid.Empty));
        }
        public static bool GetMute() { bool m; Marshal.ThrowExceptionForHR(Vol().GetMute(out m)); return m; }
        public static void SetMute(bool m) { Marshal.ThrowExceptionForHR(Vol().SetMute(m, Guid.Empty)); }
    }
}
'@

$script:NativeOk = $false
function Initialize-Native {
  $have = { [bool]('FocusWidgetNative.Audio' -as [type]) }
  try {
    if (-not (& $have) -and (Test-Path -LiteralPath $NativeDll)) {
      try { Add-Type -Path $NativeDll -ErrorAction Stop } catch { Write-Log $_; try { Remove-Item -LiteralPath $NativeDll -Force } catch {} }
    }
    if (-not (& $have)) {
      try {
        Add-Type -TypeDefinition $NativeCs -OutputAssembly $NativeDll -OutputType Library -ErrorAction Stop
        if (-not (& $have)) { Add-Type -Path $NativeDll -ErrorAction Stop }
      } catch { Write-Log $_ }
    }
    if (-not (& $have)) { Add-Type -TypeDefinition $NativeCs -ErrorAction Stop }
    $script:NativeOk = (& $have)
  } catch { Write-Log "Native helpers unavailable: $($_.Exception.Message)"; $script:NativeOk = $false }
}

# ─────────────────────────────── XAML ───────────────────────────────

$CommonXaml = @'
    <FontFamily x:Key="Icons">Segoe Fluent Icons, Segoe MDL2 Assets</FontFamily>

    <LinearGradientBrush x:Key="Chrome" StartPoint="0,0" EndPoint="1,1">
      <GradientStop Color="#FFFFFFFF" Offset="0"/>
      <GradientStop Color="#FFA7B1C6" Offset="0.45"/>
      <GradientStop Color="#FFE9EEF8" Offset="0.7"/>
      <GradientStop Color="#FF8E98AE" Offset="1"/>
    </LinearGradientBrush>

    <LinearGradientBrush x:Key="ChromeText" StartPoint="0,0" EndPoint="0,1">
      <GradientStop Color="#FFFFFFFF" Offset="0"/>
      <GradientStop Color="#FFE1E6F4" Offset="0.48"/>
      <GradientStop Color="#FFB4BED6" Offset="0.52"/>
      <GradientStop Color="#FFF6F8FF" Offset="1"/>
    </LinearGradientBrush>

    <LinearGradientBrush x:Key="Divider" StartPoint="0,0" EndPoint="1,0">
      <GradientStop Color="#00FFFFFF" Offset="0"/>
      <GradientStop Color="#38FFFFFF" Offset="0.5"/>
      <GradientStop Color="#00FFFFFF" Offset="1"/>
    </LinearGradientBrush>

    <ContextMenu x:Key="EnMenu">
      <MenuItem Header="Cut" Command="ApplicationCommands.Cut"/>
      <MenuItem Header="Copy" Command="ApplicationCommands.Copy"/>
      <MenuItem Header="Paste" Command="ApplicationCommands.Paste"/>
      <Separator/>
      <MenuItem Header="Select all" Command="ApplicationCommands.SelectAll"/>
    </ContextMenu>

    <Style x:Key="IconBtn" TargetType="Button">
      <Setter Property="Focusable" Value="False"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Foreground" Value="#B3F2F4FF"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="FontFamily" Value="{StaticResource Icons}"/>
      <Setter Property="FontSize" Value="12"/>
      <Setter Property="Width" Value="28"/>
      <Setter Property="Height" Value="28"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="{TemplateBinding Background}" CornerRadius="9">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#1FFFFFFF"/>
                <Setter Property="Foreground" Value="#FFFFFFFF"/>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#33FFFFFF"/>
              </Trigger>
              <Trigger Property="Tag" Value="on">
                <Setter TargetName="bd" Property="Background" Value="#26FFFFFF"/>
                <Setter Property="Foreground" Value="#FFFFFFFF"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="PillBtn" TargetType="Button">
      <Setter Property="Focusable" Value="False"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Foreground" Value="#D9F2F4FF"/>
      <Setter Property="Background" Value="#14FFFFFF"/>
      <Setter Property="FontSize" Value="12"/>
      <Setter Property="Padding" Value="13,6"/>
      <Setter Property="Margin" Value="3,0"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="{TemplateBinding Background}" CornerRadius="13" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#29FFFFFF"/>
              </Trigger>
              <Trigger Property="Tag" Value="sel">
                <Setter TargetName="bd" Property="Background" Value="{StaticResource Chrome}"/>
                <Setter Property="Foreground" Value="#FF151722"/>
                <Setter Property="FontWeight" Value="SemiBold"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="TabBtn" TargetType="Button">
      <Setter Property="Focusable" Value="False"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Foreground" Value="#80F2F4FF"/>
      <Setter Property="FontSize" Value="11"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Margin" Value="0,0,14,0"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border Background="Transparent" Padding="0,2">
              <StackPanel>
                <ContentPresenter HorizontalAlignment="Left"/>
                <Border x:Name="ul" Height="2" CornerRadius="1" Margin="0,3,0,0" Background="Transparent"/>
              </StackPanel>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter Property="Foreground" Value="#CCFFFFFF"/>
              </Trigger>
              <Trigger Property="Tag" Value="sel">
                <Setter TargetName="ul" Property="Background" Value="{StaticResource Chrome}"/>
                <Setter Property="Foreground" Value="#FFFFFFFF"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="DotBtn" TargetType="Button">
      <Setter Property="Focusable" Value="False"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Width" Value="14"/>
      <Setter Property="Height" Value="14"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Grid Background="Transparent">
              <Ellipse Fill="{TemplateBinding Background}"/>
              <Ellipse x:Name="ring" Stroke="#66FFFFFF" StrokeThickness="1"/>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="ring" Property="Stroke" Value="#FFFFFFFF"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="PlayBtn" TargetType="Button">
      <Setter Property="Focusable" Value="False"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Width" Value="58"/>
      <Setter Property="Height" Value="58"/>
      <Setter Property="Foreground" Value="#FF141621"/>
      <Setter Property="FontFamily" Value="{StaticResource Icons}"/>
      <Setter Property="FontSize" Value="19"/>
      <Setter Property="RenderTransformOrigin" Value="0.5,0.5"/>
      <Setter Property="RenderTransform">
        <Setter.Value><ScaleTransform/></Setter.Value>
      </Setter>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Grid>
              <Ellipse x:Name="el" Fill="{TemplateBinding Background}">
                <Ellipse.Effect>
                  <DropShadowEffect BlurRadius="24" ShadowDepth="0" Opacity="0.5" Color="#FFC4CEFF"/>
                </Ellipse.Effect>
              </Ellipse>
              <Ellipse Margin="1.5" StrokeThickness="1" Stroke="#80FFFFFF"/>
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="el" Property="Opacity" Value="0.9"/>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter Property="RenderTransform">
                  <Setter.Value><ScaleTransform ScaleX="0.94" ScaleY="0.94"/></Setter.Value>
                </Setter>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="Switch" TargetType="CheckBox">
      <Setter Property="Focusable" Value="False"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Foreground" Value="#E6F2F4FF"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="Margin" Value="0,5"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="CheckBox">
            <Grid Background="Transparent">
              <Grid.ColumnDefinitions>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
              </Grid.ColumnDefinitions>
              <ContentPresenter VerticalAlignment="Center" Margin="0,0,10,0"/>
              <Border x:Name="track" Grid.Column="1" Width="40" Height="22" CornerRadius="11"
                      Background="#26FFFFFF" BorderBrush="#33FFFFFF" BorderThickness="1">
                <Ellipse x:Name="thumb" Width="14" Height="14" Margin="4,0" HorizontalAlignment="Left" Fill="#B3FFFFFF"/>
              </Border>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="track" Property="Background" Value="{StaticResource Chrome}"/>
                <Setter TargetName="thumb" Property="HorizontalAlignment" Value="Right"/>
                <Setter TargetName="thumb" Property="Fill" Value="#FF151722"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="TaskCheck" TargetType="CheckBox">
      <Setter Property="Focusable" Value="False"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="VerticalAlignment" Value="Center"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="CheckBox">
            <Grid Width="18" Height="18" Background="Transparent">
              <Ellipse x:Name="ring" Stroke="#73FFFFFF" StrokeThickness="1.5"/>
              <Ellipse x:Name="fill" Fill="{StaticResource Chrome}" Visibility="Collapsed"/>
              <TextBlock x:Name="mark" Text="&#xE73E;" FontFamily="{StaticResource Icons}" FontSize="10"
                         Foreground="#FF151722" HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed"/>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="ring" Property="Stroke" Value="#E6FFFFFF"/>
              </Trigger>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="fill" Property="Visibility" Value="Visible"/>
                <Setter TargetName="mark" Property="Visibility" Value="Visible"/>
                <Setter TargetName="ring" Property="Stroke" Value="Transparent"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="Input" TargetType="TextBox">
      <Setter Property="Foreground" Value="#F2F4FF"/>
      <Setter Property="CaretBrush" Value="#FFFFFFFF"/>
      <Setter Property="SelectionBrush" Value="#FF8FA2FF"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="ContextMenu" Value="{StaticResource EnMenu}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="TextBox">
            <ScrollViewer x:Name="PART_ContentHost" Background="Transparent" VerticalAlignment="Center" Focusable="False"/>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="NoteBox" TargetType="TextBox">
      <Setter Property="Foreground" Value="#F2F4FF"/>
      <Setter Property="CaretBrush" Value="#FFFFFFFF"/>
      <Setter Property="SelectionBrush" Value="#FF8FA2FF"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="FontSize" Value="13.5"/>
      <Setter Property="AcceptsReturn" Value="True"/>
      <Setter Property="AcceptsTab" Value="True"/>
      <Setter Property="TextWrapping" Value="Wrap"/>
      <Setter Property="ContextMenu" Value="{StaticResource EnMenu}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="TextBox">
            <ScrollViewer x:Name="PART_ContentHost" Background="Transparent" Focusable="False"
                          VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled"/>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="ScrollBar">
      <Setter Property="ContextMenuService.IsEnabled" Value="False"/>
      <Setter Property="Width" Value="6"/>
      <Setter Property="MinWidth" Value="6"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent">
              <Track x:Name="PART_Track" IsDirectionReversed="True" Orientation="{TemplateBinding Orientation}">
                <Track.Thumb>
                  <Thumb>
                    <Thumb.Template>
                      <ControlTemplate TargetType="Thumb">
                        <Border CornerRadius="3" Background="#40FFFFFF"/>
                      </ControlTemplate>
                    </Thumb.Template>
                  </Thumb>
                </Track.Thumb>
              </Track>
            </Grid>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="BarRB" TargetType="RepeatButton">
      <Setter Property="Focusable" Value="False"/>
      <Setter Property="IsTabStop" Value="False"/>
      <Setter Property="OverridesDefaultStyle" Value="True"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="RepeatButton">
            <Border Background="Transparent">
              <Border Height="4" CornerRadius="2" Background="{TemplateBinding Background}" VerticalAlignment="Center"/>
            </Border>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="VolSlider" TargetType="Slider">
      <Setter Property="Focusable" Value="False"/>
      <Setter Property="Minimum" Value="0"/>
      <Setter Property="Maximum" Value="100"/>
      <Setter Property="IsMoveToPointEnabled" Value="True"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Slider">
            <Grid Height="18" Background="Transparent">
              <Track x:Name="PART_Track">
                <Track.DecreaseRepeatButton>
                  <RepeatButton Style="{StaticResource BarRB}" Background="{StaticResource Chrome}"/>
                </Track.DecreaseRepeatButton>
                <Track.IncreaseRepeatButton>
                  <RepeatButton Style="{StaticResource BarRB}" Background="#26FFFFFF"/>
                </Track.IncreaseRepeatButton>
                <Track.Thumb>
                  <Thumb Width="12" Height="12" Focusable="False">
                    <Thumb.Template>
                      <ControlTemplate TargetType="Thumb">
                        <Ellipse Fill="#FFFFFFFF">
                          <Ellipse.Effect>
                            <DropShadowEffect BlurRadius="6" ShadowDepth="0" Opacity="0.5" Color="#FFFFFFFF"/>
                          </Ellipse.Effect>
                        </Ellipse>
                      </ControlTemplate>
                    </Thumb.Template>
                  </Thumb>
                </Track.Thumb>
              </Track>
            </Grid>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
'@

$MainXamlTpl = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Focus Widget" Width="380" MinWidth="380" MaxWidth="380" SizeToContent="Height" Language="en-US"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        ResizeMode="NoResize" ShowInTaskbar="False" UseLayoutRounding="True"
        FontFamily="Segoe UI" Foreground="#F2F4FF">
  <Window.Resources>
<!--COMMON-->
  </Window.Resources>

  <Grid x:Name="Root" Margin="20">
    <!-- glass -->
    <Border x:Name="Glass" CornerRadius="26">
      <Border.Background>
        <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
          <GradientStop Color="#D8191C2E" Offset="0"/>
          <GradientStop Color="#CC20243A" Offset="0.5"/>
          <GradientStop Color="#D8121420" Offset="1"/>
        </LinearGradientBrush>
      </Border.Background>
      <Border.Effect>
        <DropShadowEffect BlurRadius="30" ShadowDepth="8" Direction="270" Opacity="0.55" Color="#000000"/>
      </Border.Effect>
    </Border>

    <!-- colour blobs under the glass -->
    <Canvas x:Name="Blobs" IsHitTestVisible="False">
      <Ellipse x:Name="BlobA" Width="290" Height="290" Canvas.Left="-120" Canvas.Top="-130">
        <Ellipse.Fill>
          <RadialGradientBrush>
            <GradientStop Color="#757B5CFF" Offset="0"/>
            <GradientStop Color="#007B5CFF" Offset="1"/>
          </RadialGradientBrush>
        </Ellipse.Fill>
        <Ellipse.RenderTransform><TranslateTransform/></Ellipse.RenderTransform>
      </Ellipse>
      <Ellipse x:Name="BlobB" Width="300" Height="300" Canvas.Right="-130" Canvas.Bottom="-120">
        <Ellipse.Fill>
          <RadialGradientBrush>
            <GradientStop Color="#661EC8FF" Offset="0"/>
            <GradientStop Color="#001EC8FF" Offset="1"/>
          </RadialGradientBrush>
        </Ellipse.Fill>
        <Ellipse.RenderTransform><TranslateTransform/></Ellipse.RenderTransform>
      </Ellipse>
      <Ellipse x:Name="BlobC" Width="220" Height="220" Canvas.Right="-90" Canvas.Top="260">
        <Ellipse.Fill>
          <RadialGradientBrush>
            <GradientStop Color="#40FF4FD8" Offset="0"/>
            <GradientStop Color="#00FF4FD8" Offset="1"/>
          </RadialGradientBrush>
        </Ellipse.Fill>
        <Ellipse.RenderTransform><TranslateTransform/></Ellipse.RenderTransform>
      </Ellipse>
    </Canvas>

    <!-- sheen and metal rim -->
    <Border x:Name="Sheen" CornerRadius="26" IsHitTestVisible="False">
      <Border.Background>
        <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
          <GradientStop Color="#2EFFFFFF" Offset="0"/>
          <GradientStop Color="#0AFFFFFF" Offset="0.2"/>
          <GradientStop Color="#00FFFFFF" Offset="0.4"/>
        </LinearGradientBrush>
      </Border.Background>
    </Border>
    <Border x:Name="Rim" CornerRadius="26" BorderThickness="1.5" IsHitTestVisible="False" Opacity="0.9"/>

    <StackPanel x:Name="Body" Margin="22,16,22,20">
      <!-- header -->
      <Grid x:Name="HeaderRow">
        <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
          <Ellipse x:Name="ModeDot" Width="8" Height="8" Margin="2,0,8,0"/>
          <TextBlock Text="Focus" FontSize="13" FontWeight="SemiBold" VerticalAlignment="Center"/>
          <TextBlock x:Name="ClockText" Text="00:00" FontSize="12" Opacity="0.45" Margin="8,0,0,0" VerticalAlignment="Center"/>
        </StackPanel>
        <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
          <Button x:Name="MiniBtn" Style="{StaticResource IconBtn}" Content="&#xE73F;" ToolTip="Mini mode"/>
          <Button x:Name="PinBtn" Style="{StaticResource IconBtn}" Content="&#xE718;" ToolTip="Always on top"/>
          <Button x:Name="SettingsBtn" Style="{StaticResource IconBtn}" Content="&#xE713;" ToolTip="Settings"/>
          <Button x:Name="HideBtn" Style="{StaticResource IconBtn}" Content="&#xE921;" ToolTip="Hide to tray"/>
          <Button x:Name="CloseBtn" Style="{StaticResource IconBtn}" Content="&#xE8BB;" FontSize="10" ToolTip="Close"/>
        </StackPanel>
      </Grid>

      <!-- mini capsule (pill) -->
      <StackPanel x:Name="CapsulePanel" Orientation="Horizontal" Visibility="Collapsed">
        <Ellipse x:Name="CapDot" Width="7" Height="7" Margin="0,0,8,0" VerticalAlignment="Center"/>
        <TextBlock x:Name="CapTime" Text="25:00" FontSize="18" FontWeight="Light" VerticalAlignment="Center"
                   Typography.NumeralAlignment="Tabular" Foreground="{StaticResource ChromeText}"/>
        <Button x:Name="CapPlayBtn" Style="{StaticResource IconBtn}" Width="26" Height="26" FontSize="11"
                Content="&#xE768;" Margin="6,0,0,0" ToolTip="Start / pause"/>
        <StackPanel x:Name="CapWx" Orientation="Horizontal" VerticalAlignment="Center" Margin="4,0,0,0">
          <Grid x:Name="CapWxIcon" Width="18" Height="18"/>
          <TextBlock x:Name="CapWxTemp" FontSize="12.5" Margin="4,0,0,0" VerticalAlignment="Center"/>
        </StackPanel>
        <Button x:Name="CapExpandBtn" Style="{StaticResource IconBtn}" Width="24" Height="24" FontSize="10"
                Content="&#xE740;" Margin="6,0,0,0" ToolTip="Expand"/>
      </StackPanel>

      <!-- main screen -->
      <ScrollViewer x:Name="MainScroll" Focusable="False" VerticalScrollBarVisibility="Auto"
                    HorizontalScrollBarVisibility="Disabled" Margin="0,0,-10,0" Padding="0,0,10,0">
        <StackPanel x:Name="MainPanel">

          <!-- weather -->
          <Border x:Name="WeatherCard" CornerRadius="18" Background="#12FFFFFF" BorderBrush="#1FFFFFFF" BorderThickness="1"
                  Padding="14,12,10,10" Margin="0,14,0,0">
            <StackPanel>
              <Grid>
                <Grid.ColumnDefinitions>
                  <ColumnDefinition Width="Auto"/>
                  <ColumnDefinition Width="Auto"/>
                  <ColumnDefinition Width="*"/>
                  <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <Grid x:Name="WxIconNow" Width="44" Height="44" VerticalAlignment="Center"/>
                <TextBlock x:Name="WxTemp" Grid.Column="1" Text="--°" FontSize="32" FontWeight="Light" Margin="10,0,0,0"
                           VerticalAlignment="Center" Typography.NumeralAlignment="Tabular" Foreground="{StaticResource ChromeText}"/>
                <StackPanel Grid.Column="2" Margin="12,0,4,0" VerticalAlignment="Center">
                  <TextBlock x:Name="WxDesc" Text="Loading weather…" FontSize="13" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
                  <TextBlock x:Name="WxPlace" FontSize="11.5" Opacity="0.55" TextTrimming="CharacterEllipsis"/>
                </StackPanel>
                <Button x:Name="WxCollapseBtn" Grid.Column="3" Style="{StaticResource IconBtn}" VerticalAlignment="Top"
                        Width="24" Height="24" FontSize="10" Content="&#xE70E;" ToolTip="Collapse weather"/>
              </Grid>
              <StackPanel x:Name="WxDetails">
                <TextBlock x:Name="WxMeta" FontSize="11.5" Opacity="0.6" Margin="0,8,0,0" TextTrimming="CharacterEllipsis"/>
                <StackPanel Orientation="Horizontal" Margin="0,10,0,0">
                  <Button x:Name="WxHourlyTab" Style="{StaticResource TabBtn}" Content="HOURLY"/>
                  <Button x:Name="WxDailyTab" Style="{StaticResource TabBtn}" Content="5 DAYS"/>
                </StackPanel>
                <UniformGrid x:Name="WxStrip" Rows="1" Columns="6" Margin="0,6,0,0"/>
              </StackPanel>
            </StackPanel>
          </Border>

          <!-- crypto ticker -->
          <Border x:Name="CryptoBar" CornerRadius="14" Background="#0FFFFFFF" BorderBrush="#14FFFFFF" BorderThickness="1"
                  Padding="8,7" Margin="0,10,0,0">
            <UniformGrid x:Name="CryptoGrid" Rows="1" Columns="3"/>
          </Border>

          <!-- now playing -->
          <Border x:Name="MediaCard" CornerRadius="18" Background="#12FFFFFF" BorderBrush="#1FFFFFFF" BorderThickness="1"
                  Padding="10,10,10,8" Margin="0,10,0,0" Visibility="Collapsed">
            <StackPanel>
              <Grid>
                <Grid.ColumnDefinitions>
                  <ColumnDefinition Width="Auto"/>
                  <ColumnDefinition Width="*"/>
                  <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <Grid Width="42" Height="42">
                  <Border CornerRadius="10" Background="#1AFFFFFF"/>
                  <TextBlock x:Name="ArtGlyph" Text="&#xE8D6;" FontFamily="{StaticResource Icons}" FontSize="16" Opacity="0.6"
                             HorizontalAlignment="Center" VerticalAlignment="Center"/>
                  <Border x:Name="ArtImg" CornerRadius="10" Visibility="Collapsed"/>
                </Grid>
                <StackPanel Grid.Column="1" Margin="10,0,6,0" VerticalAlignment="Center">
                  <TextBlock x:Name="MediaTitle" FontSize="13" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
                  <TextBlock x:Name="MediaArtist" FontSize="11.5" Opacity="0.55" TextTrimming="CharacterEllipsis"/>
                </StackPanel>
                <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Center">
                  <Button x:Name="MediaPrevBtn" Style="{StaticResource IconBtn}" Width="30" Height="30" Content="&#xE892;" ToolTip="Previous"/>
                  <Button x:Name="MediaPlayBtn" Style="{StaticResource IconBtn}" Width="34" Height="34" FontSize="15" Content="&#xE768;" ToolTip="Play / pause"/>
                  <Button x:Name="MediaNextBtn" Style="{StaticResource IconBtn}" Width="30" Height="30" Content="&#xE893;" ToolTip="Next"/>
                </StackPanel>
              </Grid>
              <Grid Margin="0,9,0,0">
                <Grid.ColumnDefinitions>
                  <ColumnDefinition Width="*"/>
                  <ColumnDefinition Width="Auto"/>
                  <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <Border x:Name="MediaTrack" Height="3" CornerRadius="1.5" Background="#1FFFFFFF" VerticalAlignment="Center">
                  <Border x:Name="MediaProgress" HorizontalAlignment="Left" Width="0" CornerRadius="1.5"/>
                </Border>
                <Button x:Name="VolBtn" Grid.Column="1" Style="{StaticResource IconBtn}" Width="26" Height="26" FontSize="12"
                        Content="&#xE767;" Margin="10,0,2,0" ToolTip="Mute / unmute"/>
                <Slider x:Name="VolSlider" Grid.Column="2" Width="80" Style="{StaticResource VolSlider}" VerticalAlignment="Center"
                        ToolTip="System volume"/>
              </Grid>
            </StackPanel>
          </Border>

          <!-- timer -->
          <StackPanel Orientation="Horizontal" HorizontalAlignment="Center" Margin="0,14,0,0">
            <Button x:Name="ModeFocus" Style="{StaticResource PillBtn}" Content="Focus"/>
            <Button x:Name="ModeShort" Style="{StaticResource PillBtn}" Content="Break"/>
            <Button x:Name="ModeLong" Style="{StaticResource PillBtn}" Content="Long break"/>
          </StackPanel>

          <Grid x:Name="RingBox" Width="190" Height="190" Margin="0,10,0,0" HorizontalAlignment="Center" Background="Transparent"
                ToolTip="Scroll to change the time (Shift = 5 min)">
            <Ellipse x:Name="Halo" Opacity="0.08" IsHitTestVisible="False">
              <Ellipse.Fill>
                <RadialGradientBrush>
                  <GradientStop Color="#008FA2FF" Offset="0"/>
                  <GradientStop Color="#008FA2FF" Offset="0.66"/>
                  <GradientStop Color="#AA8FA2FF" Offset="0.88"/>
                  <GradientStop Color="#008FA2FF" Offset="1"/>
                </RadialGradientBrush>
              </Ellipse.Fill>
            </Ellipse>
            <Viewbox IsHitTestVisible="False">
              <Canvas Width="200" Height="200">
                <Canvas x:Name="Liquid" Width="200" Height="200">
                  <Canvas.Clip>
                    <EllipseGeometry Center="100,100" RadiusX="80" RadiusY="80"/>
                  </Canvas.Clip>
                  <Canvas x:Name="WaveLayer">
                    <Canvas.RenderTransform><TranslateTransform/></Canvas.RenderTransform>
                    <Path x:Name="WaveBack" Opacity="0.22">
                      <Path.RenderTransform><TranslateTransform/></Path.RenderTransform>
                    </Path>
                    <Path x:Name="WaveFront" Opacity="0.42">
                      <Path.RenderTransform><TranslateTransform/></Path.RenderTransform>
                    </Path>
                  </Canvas>
                </Canvas>
                <Ellipse Width="176" Height="176" Canvas.Left="12" Canvas.Top="12" Stroke="#1CFFFFFF" StrokeThickness="10"/>
                <Path x:Name="Arc" StrokeThickness="10" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
                <Ellipse x:Name="Knob" Width="14" Height="14" Fill="#FFFFFFFF">
                  <Ellipse.Effect>
                    <DropShadowEffect BlurRadius="16" ShadowDepth="0" Opacity="0.95" Color="#FFFFFFFF"/>
                  </Ellipse.Effect>
                </Ellipse>
              </Canvas>
            </Viewbox>
            <StackPanel VerticalAlignment="Center" HorizontalAlignment="Center" IsHitTestVisible="False">
              <TextBlock x:Name="TimeText" Text="25:00" FontSize="44" FontWeight="Light" HorizontalAlignment="Center"
                         Typography.NumeralAlignment="Tabular" Foreground="{StaticResource ChromeText}">
                <TextBlock.Effect>
                  <DropShadowEffect BlurRadius="12" ShadowDepth="0" Opacity="0.6" Color="#FF0A0B18"/>
                </TextBlock.Effect>
              </TextBlock>
              <TextBlock x:Name="ModeText" Text="FOCUS" FontSize="11" FontWeight="SemiBold" Opacity="0.65"
                         HorizontalAlignment="Center" Margin="0,-2,0,0"/>
            </StackPanel>
          </Grid>

          <TextBlock x:Name="CurrentTask" FontSize="12.5" Opacity="0.85" HorizontalAlignment="Center"
                     TextTrimming="CharacterEllipsis" MaxWidth="280" Margin="0,6,0,0"/>

          <StackPanel Orientation="Horizontal" HorizontalAlignment="Center" Margin="0,10,0,0">
            <Button x:Name="ResetBtn" Style="{StaticResource IconBtn}" Width="42" Height="42" FontSize="15"
                    Content="&#xE72C;" ToolTip="Reset" VerticalAlignment="Center"/>
            <Button x:Name="PlayBtn" Style="{StaticResource PlayBtn}" Content="&#xE768;" Margin="20,0"/>
            <Button x:Name="SkipBtn" Style="{StaticResource IconBtn}" Width="42" Height="42" FontSize="15"
                    Content="&#xE893;" ToolTip="Skip" VerticalAlignment="Center"/>
          </StackPanel>

          <StackPanel Orientation="Horizontal" HorizontalAlignment="Center" Margin="0,12,0,0">
            <StackPanel x:Name="Dots" Orientation="Horizontal" VerticalAlignment="Center">
              <Ellipse Width="7" Height="7" Margin="2,0" Fill="#33FFFFFF"/>
              <Ellipse Width="7" Height="7" Margin="2,0" Fill="#33FFFFFF"/>
              <Ellipse Width="7" Height="7" Margin="2,0" Fill="#33FFFFFF"/>
              <Ellipse Width="7" Height="7" Margin="2,0" Fill="#33FFFFFF"/>
            </StackPanel>
            <TextBlock x:Name="StatsText" FontSize="11.5" Opacity="0.5" Margin="10,0,0,0" VerticalAlignment="Center"/>
          </StackPanel>

          <Border Height="1" Margin="0,14,0,10" Background="{StaticResource Divider}"/>

          <!-- tabs -->
          <Grid>
            <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
              <Button x:Name="TabTasks" Style="{StaticResource TabBtn}" Content="TASKS"/>
              <Button x:Name="TabNotes" Style="{StaticResource TabBtn}" Content="NOTES"/>
            </StackPanel>
            <Button x:Name="CollapseBtn" Style="{StaticResource IconBtn}" HorizontalAlignment="Right"
                    Content="&#xE70E;" FontSize="10" ToolTip="Collapse / expand"/>
          </Grid>

          <StackPanel x:Name="TabContent">
            <!-- tasks -->
            <StackPanel x:Name="TasksArea">
              <Border CornerRadius="12" Background="#14FFFFFF" BorderBrush="#1FFFFFFF" BorderThickness="1"
                      Margin="0,8,0,6" Padding="12,0,4,0" Height="38">
                <Grid>
                  <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                  </Grid.ColumnDefinitions>
                  <TextBlock x:Name="Placeholder" Text="New task… (Enter)" Opacity="0.35" FontSize="13"
                             VerticalAlignment="Center" IsHitTestVisible="False"/>
                  <TextBox x:Name="TaskInput" Style="{StaticResource Input}" MaxLength="140" VerticalAlignment="Center"/>
                  <Button x:Name="AddBtn" Grid.Column="1" Style="{StaticResource IconBtn}" Content="&#xE710;" ToolTip="Add"/>
                </Grid>
              </Border>
              <ScrollViewer Focusable="False" MaxHeight="160" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
                <StackPanel x:Name="TasksPanel"/>
              </ScrollViewer>
              <TextBlock x:Name="EmptyText" Text="Nothing here yet — add your first task" FontSize="12" Opacity="0.35"
                         HorizontalAlignment="Center" Margin="0,6,0,2"/>
            </StackPanel>

            <!-- notes -->
            <StackPanel x:Name="NotesArea" Visibility="Collapsed">
              <Border CornerRadius="12" Background="#14FFFFFF" BorderBrush="#1FFFFFFF" BorderThickness="1"
                      Margin="0,8,0,6" Padding="10,8,6,8" Height="150">
                <Grid>
                  <TextBlock x:Name="ScratchPlaceholder" Text="Quick notes… saved automatically" Opacity="0.35" FontSize="13.5"
                             Margin="2,0,0,0" IsHitTestVisible="False"/>
                  <TextBox x:Name="ScratchBox" Style="{StaticResource NoteBox}"/>
                </Grid>
              </Border>
              <WrapPanel Margin="-3,0,0,0">
                <Button x:Name="PinScratchBtn" Style="{StaticResource PillBtn}" Content="Pin as sticky" Margin="3,3"
                        ToolTip="Move this text into a sticky note on the desktop"/>
                <Button x:Name="NewStickyBtn" Style="{StaticResource PillBtn}" Content="New sticky" Margin="3,3"/>
                <Button x:Name="ShowStickiesBtn" Style="{StaticResource PillBtn}" Content="Show all" Margin="3,3"/>
              </WrapPanel>
            </StackPanel>

          </StackPanel>
        </StackPanel>
      </ScrollViewer>

      <!-- settings -->
      <ScrollViewer x:Name="SettingsScroll" Focusable="False" Visibility="Collapsed" VerticalScrollBarVisibility="Auto"
                    HorizontalScrollBarVisibility="Disabled" Margin="0,0,-10,0" Padding="0,0,10,0">
        <StackPanel x:Name="SettingsPanel" Margin="0,16,0,0">
          <TextBlock Text="Settings" FontSize="18" FontWeight="SemiBold" Margin="0,0,0,14"/>

          <TextBlock Text="DURATION  ·  FOCUS / BREAK" FontSize="11" FontWeight="SemiBold" Opacity="0.55"/>
          <WrapPanel Margin="-3,8,0,2">
            <Button x:Name="Preset1" Style="{StaticResource PillBtn}" Content="25 / 5" Margin="3,3"/>
            <Button x:Name="Preset2" Style="{StaticResource PillBtn}" Content="50 / 10" Margin="3,3"/>
            <Button x:Name="Preset3" Style="{StaticResource PillBtn}" Content="15 / 3" Margin="3,3"/>
            <Button x:Name="Preset4" Style="{StaticResource PillBtn}" Content="90 / 20" Margin="3,3"/>
            <Button x:Name="PresetC" Style="{StaticResource PillBtn}" Content="Custom" Margin="3,3"/>
          </WrapPanel>
          <UniformGrid Rows="1" Columns="3" Margin="0,8,0,0">
            <StackPanel Margin="0,0,6,0">
              <TextBlock Text="Focus, min" FontSize="11" Opacity="0.5"/>
              <Border CornerRadius="10" Background="#14FFFFFF" BorderBrush="#1FFFFFFF" BorderThickness="1" Height="34" Margin="0,4,0,0">
                <TextBox x:Name="CusFocus" Style="{StaticResource Input}" TextAlignment="Center" MaxLength="3"/>
              </Border>
            </StackPanel>
            <StackPanel Margin="3,0,3,0">
              <TextBlock Text="Break, min" FontSize="11" Opacity="0.5"/>
              <Border CornerRadius="10" Background="#14FFFFFF" BorderBrush="#1FFFFFFF" BorderThickness="1" Height="34" Margin="0,4,0,0">
                <TextBox x:Name="CusShort" Style="{StaticResource Input}" TextAlignment="Center" MaxLength="3"/>
              </Border>
            </StackPanel>
            <StackPanel Margin="6,0,0,0">
              <TextBlock Text="Long break, min" FontSize="11" Opacity="0.5"/>
              <Border CornerRadius="10" Background="#14FFFFFF" BorderBrush="#1FFFFFFF" BorderThickness="1" Height="34" Margin="0,4,0,0">
                <TextBox x:Name="CusLong" Style="{StaticResource Input}" TextAlignment="Center" MaxLength="3"/>
              </Border>
            </StackPanel>
          </UniformGrid>
          <TextBlock x:Name="PresetHint" FontSize="11.5" Opacity="0.45" Margin="0,8,0,16" TextWrapping="Wrap"/>

          <TextBlock Text="WEATHER" FontSize="11" FontWeight="SemiBold" Opacity="0.55"/>
          <Border CornerRadius="12" Background="#14FFFFFF" BorderBrush="#1FFFFFFF" BorderThickness="1"
                  Margin="0,8,0,6" Padding="12,0,4,0" Height="38">
            <Grid>
              <Grid.ColumnDefinitions>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
              </Grid.ColumnDefinitions>
              <TextBlock x:Name="CityPlaceholder" Text="City, e.g. London" Opacity="0.35" FontSize="13"
                         VerticalAlignment="Center" IsHitTestVisible="False"/>
              <TextBox x:Name="CityInput" Style="{StaticResource Input}" MaxLength="80" VerticalAlignment="Center"/>
              <Button x:Name="CitySetBtn" Grid.Column="1" Style="{StaticResource IconBtn}" Content="&#xE721;" ToolTip="Find city"/>
            </Grid>
          </Border>
          <TextBlock x:Name="CityHint" FontSize="11.5" Opacity="0.55" TextWrapping="Wrap"/>
          <WrapPanel Margin="-3,8,0,4">
            <Button x:Name="LocateBtn" Style="{StaticResource PillBtn}" Content="Use my location" Margin="3,3"/>
          </WrapPanel>
          <CheckBox x:Name="ChkWeather" Style="{StaticResource Switch}" Content="Show weather"/>
          <CheckBox x:Name="ChkFahrenheit" Style="{StaticResource Switch}" Content="Fahrenheit (°F)"/>
          <TextBlock Text="Weather data by Open-Meteo.com" FontSize="10.5" Opacity="0.35" Margin="0,2,0,16"/>

          <TextBlock Text="CRYPTO" FontSize="11" FontWeight="SemiBold" Opacity="0.55"/>
          <CheckBox x:Name="ChkCrypto" Style="{StaticResource Switch}" Content="Show crypto prices" Margin="0,6,0,4"/>
          <Border CornerRadius="12" Background="#14FFFFFF" BorderBrush="#1FFFFFFF" BorderThickness="1"
                  Margin="0,4,0,6" Padding="12,0,4,0" Height="38">
            <Grid>
              <Grid.ColumnDefinitions>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
              </Grid.ColumnDefinitions>
              <TextBlock x:Name="CoinsPlaceholder" Text="BTC, ETH, SOL" Opacity="0.35" FontSize="13"
                         VerticalAlignment="Center" IsHitTestVisible="False"/>
              <TextBox x:Name="CoinsInput" Style="{StaticResource Input}" MaxLength="60" VerticalAlignment="Center"/>
              <Button x:Name="CoinsSetBtn" Grid.Column="1" Style="{StaticResource IconBtn}" Content="&#xE73E;" ToolTip="Apply"/>
            </Grid>
          </Border>
          <TextBlock x:Name="CoinsHint" Text="Up to 4 tickers, comma-separated. Prices in USD from Binance / CoinGecko."
                     FontSize="11.5" Opacity="0.45" TextWrapping="Wrap" Margin="0,0,0,16"/>

          <TextBlock Text="MEDIA" FontSize="11" FontWeight="SemiBold" Opacity="0.55"/>
          <CheckBox x:Name="ChkMedia" Style="{StaticResource Switch}" Content="Show now playing (Spotify, YouTube…)" Margin="0,6,0,16"/>

          <TextBlock Text="GENERAL" FontSize="11" FontWeight="SemiBold" Opacity="0.55" Margin="0,0,0,4"/>
          <CheckBox x:Name="ChkAutoNext" Style="{StaticResource Switch}" Content="Auto-start next timer"/>
          <CheckBox x:Name="ChkSound" Style="{StaticResource Switch}" Content="Sound when a session ends"/>
          <CheckBox x:Name="ChkAnim" Style="{StaticResource Switch}" Content="Liquid metal animation"/>
          <CheckBox x:Name="ChkStartup" Style="{StaticResource Switch}" Content="Launch with Windows"/>
          <WrapPanel Margin="-3,14,0,0">
            <Button x:Name="ClearDoneBtn" Style="{StaticResource PillBtn}" Content="Clear completed tasks" Margin="3,3"/>
            <Button x:Name="ExitBtn" Style="{StaticResource PillBtn}" Content="Quit widget" Margin="3,3"/>
          </WrapPanel>
          <Button x:Name="BackBtn" Style="{StaticResource PillBtn}" Content="Done" Tag="sel"
                  HorizontalAlignment="Stretch" Margin="0,16,0,0" Padding="12,9"/>
        </StackPanel>
      </ScrollViewer>
    </StackPanel>
  </Grid>
</Window>
'@

$NoteXamlTpl = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Sticky note" Width="270" Height="250" MinWidth="190" MinHeight="150" Language="en-US"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        ResizeMode="NoResize" ShowInTaskbar="False" UseLayoutRounding="True"
        FontFamily="Segoe UI" Foreground="#F2F4FF">
  <Window.Resources>
<!--COMMON-->
  </Window.Resources>
  <Grid Margin="14">
    <Border x:Name="NGlass" CornerRadius="18">
      <Border.Effect>
        <DropShadowEffect BlurRadius="22" ShadowDepth="6" Direction="270" Opacity="0.5" Color="#000000"/>
      </Border.Effect>
    </Border>
    <Border CornerRadius="18" IsHitTestVisible="False">
      <Border.Background>
        <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
          <GradientStop Color="#26FFFFFF" Offset="0"/>
          <GradientStop Color="#00FFFFFF" Offset="0.4"/>
        </LinearGradientBrush>
      </Border.Background>
    </Border>
    <Border CornerRadius="18" BorderThickness="1.2" BorderBrush="{StaticResource Chrome}" Opacity="0.7" IsHitTestVisible="False"/>
    <Grid Margin="12,8,8,10">
      <Grid.RowDefinitions>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="*"/>
      </Grid.RowDefinitions>
      <Grid MinHeight="24">
        <Grid x:Name="NHeaderMain">
          <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
            <Button x:Name="NColorBtn" Style="{StaticResource DotBtn}" ToolTip="Change colour"/>
            <TextBlock x:Name="NDate" FontSize="11" Opacity="0.45" Margin="8,0,0,0" VerticalAlignment="Center"/>
          </StackPanel>
          <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
            <Button x:Name="NNewBtn" Style="{StaticResource IconBtn}" Width="24" Height="24" FontSize="11" Content="&#xE710;" ToolTip="New note"/>
            <Button x:Name="NPinBtn" Style="{StaticResource IconBtn}" Width="24" Height="24" FontSize="11" Content="&#xE718;" ToolTip="Always on top"/>
            <Button x:Name="NDelBtn" Style="{StaticResource IconBtn}" Width="24" Height="24" FontSize="11" Content="&#xE74D;" ToolTip="Delete note"/>
          </StackPanel>
        </Grid>
        <Grid x:Name="NConfirm" Visibility="Collapsed">
          <TextBlock Text="Delete this note?" FontSize="12" VerticalAlignment="Center"/>
          <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
            <Button x:Name="NConfirmYes" Style="{StaticResource PillBtn}" Content="Delete" Padding="10,3" Margin="0,0,4,0"/>
            <Button x:Name="NConfirmNo" Style="{StaticResource PillBtn}" Content="Cancel" Padding="10,3" Margin="0"/>
          </StackPanel>
        </Grid>
      </Grid>
      <TextBox x:Name="NText" Grid.Row="1" Style="{StaticResource NoteBox}" Margin="0,6,0,0"/>
      <TextBlock x:Name="NPlaceholder" Grid.Row="1" Text="Write something…" FontSize="13.5" Opacity="0.35"
                 Margin="2,6,0,0" IsHitTestVisible="False"/>
      <Thumb x:Name="NGrip" Grid.Row="1" Width="16" Height="16" HorizontalAlignment="Right" VerticalAlignment="Bottom"
             Margin="0,0,-4,-6" Cursor="SizeNWSE">
        <Thumb.Template>
          <ControlTemplate TargetType="Thumb">
            <Grid Background="Transparent">
              <Path Data="M14,4 L4,14 M14,9 L9,14" Stroke="#73FFFFFF" StrokeThickness="1.3"
                    StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
            </Grid>
          </ControlTemplate>
        </Thumb.Template>
      </Thumb>
    </Grid>
  </Grid>
</Window>
'@

$Xaml     = $MainXamlTpl.Replace('<!--COMMON-->', $CommonXaml)
$NoteXaml = $NoteXamlTpl.Replace('<!--COMMON-->', $CommonXaml)

# ─────────────────────────────── state ───────────────────────────────

$Presets = @{ 1 = @(25, 5, 15); 2 = @(50, 10, 20); 3 = @(15, 3, 10); 4 = @(90, 20, 30) }

$ModeTheme = @{
  focus = @{ label = 'FOCUS'; tray = 'focus'
             accent = @('#FFFFFFFF', '#FFAAB8FF', '#FFF1F3FF', '#FF7FDFFF', '#FFC7A7FF', '#FFFFFFFF')
             liquid = @('#FF5A4FD8', '#FF8FA2FF', '#FF46C8F0', '#FFB08CFF', '#FF5A4FD8')
             a = '#7B5CFF'; b = '#1EC8FF'; c = '#FF4FD8'; glow = '#8FA2FF' }
  short = @{ label = 'BREAK'; tray = 'break'
             accent = @('#FFFFFFFF', '#FF9FF3D3', '#FFF0FFF8', '#FF4FD7AF', '#FFB5F2FF', '#FFFFFFFF')
             liquid = @('#FF14A884', '#FF6FE8C4', '#FF2F9BFF', '#FF7CFFCB', '#FF14A884')
             a = '#14D3A0'; b = '#2F9BFF'; c = '#7CFFCB'; glow = '#6FE8C4' }
  long  = @{ label = 'LONG BREAK'; tray = 'long break'
             accent = @('#FFFFFFFF', '#FFFFD68C', '#FFFFF6E0', '#FFF2A24F', '#FFFFB9CA', '#FFFFFFFF')
             liquid = @('#FFE07A1F', '#FFFFC878', '#FFFF5C8A', '#FFFFD25C', '#FFE07A1F')
             a = '#FF8A2C'; b = '#FF4F93'; c = '#FFD25C'; glow = '#FFC878' }
}

# WMO weather codes -> icon kind + label
$WxMap = @{
  0 = @('clear', 'Clear');            1 = @('partly', 'Mostly clear');   2 = @('partly', 'Partly cloudy')
  3 = @('cloudy', 'Overcast');        45 = @('fog', 'Fog');              48 = @('fog', 'Freezing fog')
  51 = @('drizzle', 'Light drizzle'); 53 = @('drizzle', 'Drizzle');      55 = @('drizzle', 'Heavy drizzle')
  56 = @('drizzle', 'Freezing drizzle'); 57 = @('drizzle', 'Freezing drizzle')
  61 = @('rain', 'Light rain');       63 = @('rain', 'Rain');            65 = @('rain', 'Heavy rain')
  66 = @('rain', 'Freezing rain');    67 = @('rain', 'Freezing rain')
  71 = @('snow', 'Light snow');       73 = @('snow', 'Snow');            75 = @('snow', 'Heavy snow')
  77 = @('snow', 'Snow grains')
  80 = @('rain', 'Light showers');    81 = @('rain', 'Showers');         82 = @('rain', 'Heavy showers')
  85 = @('snow', 'Snow showers');     86 = @('snow', 'Heavy snow showers')
  95 = @('thunder', 'Thunderstorm');  96 = @('thunder', 'Thunderstorm, hail'); 99 = @('thunder', 'Thunderstorm, hail')
}

# CoinGecko ids for the CoinGecko fallback
$CgIds = @{
  BTC = 'bitcoin'; ETH = 'ethereum'; SOL = 'solana'; BNB = 'binancecoin'; XRP = 'ripple'; DOGE = 'dogecoin'
  TON = 'the-open-network'; ADA = 'cardano'; AVAX = 'avalanche-2'; LINK = 'chainlink'; DOT = 'polkadot'; TRX = 'tron'
  LTC = 'litecoin'; SUI = 'sui'; PEPE = 'pepe'; SHIB = 'shiba-inu'; NEAR = 'near'; APT = 'aptos'; ARB = 'arbitrum'
  OP = 'optimism'; XLM = 'stellar'; BCH = 'bitcoin-cash'; UNI = 'uniswap'; ATOM = 'cosmos'; HYPE = 'hyperliquid'
  WIF = 'dogwifcoin'; BONK = 'bonk'; TAO = 'bittensor'; ENA = 'ethena'; INJ = 'injective-protocol'
}

$NoteColors = @('#8B7BFF', '#3FD8B0', '#FFB44A', '#FF6F9C', '#4FB8FF', '#9AA4B8')

$UseMetric = $true
try { $UseMetric = (New-Object System.Globalization.RegionInfo $SysCulture.Name).IsMetric } catch {}

$D = @{
  tasks = New-Object System.Collections.ArrayList
  notes = New-Object System.Collections.ArrayList
  currentId = ''
  left = $null; top = $null
  topmost = $false; collapsed = $false; tab = 'tasks'; mini = $false
  preset = 1; customFocus = 25; customShort = 5; customLong = 15
  autoNext = $false; sound = $true; anim = $true
  statsDate = ''; statsSessions = 0; statsFocusSec = 0
  tMode = 'focus'; tRunning = $false; tEnd = ''; tRemaining = -1; tTotal = -1; tCycle = 0
  wxShow = $true; wxAuto = $true; wxLat = $null; wxLon = $null; wxPlace = ''
  wxUnitF = (-not $UseMetric); wxView = 'hourly'; wxCompact = $false
  cxShow = $true; cxCoins = 'BTC, ETH, SOL'
  mediaShow = $true
  noteText = ''
  cfgVer = 3
}

$S = @{ mode = 'focus'; running = $false; endTime = [datetime]::Now; remaining = 0.0; total = 0.0; cycle = 0 }
$W = @{ next = [datetime]::MinValue; data = $null; fetched = [datetime]::MinValue; fails = 0; locChecked = $false; query = ''; lastHour = -1 }
$X = @{ next = [datetime]::MinValue; data = $null; fetched = [datetime]::MinValue; fails = 0; src = 'binance' }
$M = @{ ok = $false; mgr = $null; mgrTask = $null; session = $null; propsTask = $null; key = ''; title = ''; artist = ''; app = ''
        playing = $false; thumbOpen = $null; thumbCopy = $null; thumbMs = $null; thumbNet = $null
        lastPoll = [datetime]::MinValue; visible = $false }
$Net = @{
  wx = @{ task = $null; client = $null; stage = ''; started = [datetime]::MinValue }
  cx = @{ task = $null; client = $null; stage = ''; started = [datetime]::MinValue }
}
$Stickies = @{}

$Inv    = [System.Globalization.CultureInfo]::InvariantCulture
$EnUS   = [System.Globalization.CultureInfo]::GetCultureInfo('en-US')
$Use12h = $SysCulture.DateTimeFormat.ShortTimePattern -match 't'
$NbSp   = [string][char]0xA0

$script:lastTip = ''
$script:notify = $null
$script:dirtyAt = $null
$script:volSync = $false
$script:volTick = [datetime]::MinValue
$script:quitting = $false
$script:cardRadius = 26.0

function Mark-Dirty { $script:dirtyAt = [datetime]::Now }

function ConvertTo-NoteObj($n) {
  [pscustomobject]@{
    id = [string]$n.id; text = [string]$n.text
    left = $(if ($null -ne $n.left) { [double]$n.left } else { $null })
    top = $(if ($null -ne $n.top) { [double]$n.top } else { $null })
    width = $(if ($n.width) { [double]$n.width } else { 270.0 })
    height = $(if ($n.height) { [double]$n.height } else { 250.0 })
    color = [int]$n.color; topmost = [bool]$n.topmost; created = [string]$n.created
  }
}

function Load-Data {
  if (-not (Test-Path -LiteralPath $DataFile)) { return }
  try {
    $j = [System.IO.File]::ReadAllText($DataFile, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
    $script:loadedCfgVer = [int]$j.cfgVer
    foreach ($k in @($D.Keys)) {
      if ($k -eq 'tasks' -or $k -eq 'notes') { continue }
      $p = $j.PSObject.Properties[$k]
      if ($p -and $null -ne $p.Value) { $D[$k] = $p.Value }
    }
    foreach ($t in @($j.tasks)) {
      if ($null -eq $t -or -not $t.text) { continue }
      [void]$D.tasks.Add([pscustomobject]@{ id = [string]$t.id; text = [string]$t.text; done = [bool]$t.done; pomos = [int]$t.pomos })
    }
    foreach ($n in @($j.notes)) {
      if ($null -eq $n -or -not $n.id) { continue }
      [void]$D.notes.Add((ConvertTo-NoteObj $n))
    }
  } catch { Write-Log $_ }
}

function Save-Data {
  try {
    $D.tMode = $S.mode; $D.tRunning = [bool]$S.running; $D.tEnd = $S.endTime.ToString('o')
    $D.tRemaining = [math]::Round([double]$S.remaining, 1); $D.tTotal = [math]::Round([double]$S.total, 1); $D.tCycle = [int]$S.cycle
    $o = [ordered]@{}
    foreach ($k in ($D.Keys | Sort-Object)) { if ($k -ne 'tasks' -and $k -ne 'notes') { $o[$k] = $D[$k] } }
    $o['tasks'] = @($D.tasks | ForEach-Object { [ordered]@{ id = $_.id; text = $_.text; done = [bool]$_.done; pomos = [int]$_.pomos } })
    $o['notes'] = @($D.notes | ForEach-Object {
      [ordered]@{ id = $_.id; text = $_.text; left = $_.left; top = $_.top; width = $_.width; height = $_.height
                  color = [int]$_.color; topmost = [bool]$_.topmost; created = $_.created } })
    $json = ConvertTo-Json -InputObject $o -Depth 5
    [System.IO.File]::WriteAllText($DataFile, $json, (New-Object System.Text.UTF8Encoding($false)))
  } catch { Write-Log $_ }
}

function Get-Minutes([string]$mode) {
  if ([int]$D.preset -eq 0) { $p = @([int]$D.customFocus, [int]$D.customShort, [int]$D.customLong) }
  else { $p = $Presets[[int]$D.preset] }
  if (-not $p) { $p = $Presets[1] }
  if ($mode -eq 'short') { return $p[1] } elseif ($mode -eq 'long') { return $p[2] } else { return $p[0] }
}

# ─────────────────────────────── WPF helpers ───────────────────────────────

function C([string]$hex) { [System.Windows.Media.Color][System.Windows.Media.ColorConverter]::ConvertFromString($hex) }
function B([string]$hex) { $b = New-Object System.Windows.Media.SolidColorBrush (C $hex); $b.Freeze(); return $b }
function Th([double]$l, [double]$t, [double]$r, [double]$b) { New-Object System.Windows.Thickness $l, $t, $r, $b }
function Vis([bool]$on) { if ($on) { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed } }

function New-MetalBrush([string[]]$cols) {
  $br = New-Object System.Windows.Media.LinearGradientBrush
  $br.StartPoint = New-Object System.Windows.Point 0, 0
  $br.EndPoint = New-Object System.Windows.Point 1, 1
  $n = $cols.Count
  for ($i = 0; $i -lt $n; $i++) {
    $gs = New-Object System.Windows.Media.GradientStop
    $gs.Color = C $cols[$i]
    $gs.Offset = $i / ($n - 1)
    [void]$br.GradientStops.Add($gs)
  }
  $rt = New-Object System.Windows.Media.RotateTransform
  $rt.CenterX = 0.5; $rt.CenterY = 0.5
  $br.RelativeTransform = $rt
  return $br
}

function New-VGrad([string[]]$cols) {
  $br = New-Object System.Windows.Media.LinearGradientBrush
  $br.StartPoint = New-Object System.Windows.Point 0, 0
  $br.EndPoint = New-Object System.Windows.Point 0.35, 1
  $n = $cols.Count
  for ($i = 0; $i -lt $n; $i++) {
    $gs = New-Object System.Windows.Media.GradientStop
    $gs.Color = C $cols[$i]
    $gs.Offset = $i / ($n - 1)
    [void]$br.GradientStops.Add($gs)
  }
  $br.Freeze()
  return $br
}

function Set-Tint($element, [string]$rgb) {
  # recolour a gradient while keeping each stop's transparency
  $br = $element.Fill
  if ($br.IsFrozen) { $br = $br.Clone(); $element.Fill = $br }
  $c = C $rgb
  foreach ($gs in $br.GradientStops) { $gs.Color = [System.Windows.Media.Color]::FromArgb($gs.Color.A, $c.R, $c.G, $c.B) }
}

function New-DA($from, $to, [double]$sec, [switch]$Reverse, [switch]$Forever, [switch]$Linear, [int]$Count = 0, [int]$Fps = 30) {
  $a = New-Object System.Windows.Media.Animation.DoubleAnimation
  $a.From = [double]$from
  $a.To = [double]$to
  $a.Duration = New-Object System.Windows.Duration ([TimeSpan]::FromSeconds($sec))
  $a.AutoReverse = [bool]$Reverse
  if ($Forever) { $a.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever }
  elseif ($Count -gt 0) { $a.RepeatBehavior = New-Object System.Windows.Media.Animation.RepeatBehavior ([double]$Count) }
  if (-not $Linear) {
    $ease = New-Object System.Windows.Media.Animation.SineEase
    $ease.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseInOut
    $a.EasingFunction = $ease
  }
  [System.Windows.Media.Animation.Timeline]::SetDesiredFrameRate($a, $Fps)
  return $a
}

function Format-Time([double]$sec) {
  $s = [int][math]::Ceiling([math]::Max(0.0, $sec))
  '{0:00}:{1:00}' -f [math]::Floor($s / 60), ($s % 60)
}

function Format-Clock([datetime]$dt) {
  if ($Use12h) { return $dt.ToString('h:mm tt', $EnUS) }
  return $dt.ToString('HH:mm', $Inv)
}

function Format-Temp($v) {
  if ($null -eq $v) { return '--°' }
  $r = [int][math]::Round([double]$v, [System.MidpointRounding]::AwayFromZero)
  if ($r -lt 0) { return "−$(-$r)°" }
  return "$r°"
}

function Format-Price([double]$v) {
  if ($v -ge 1000) { return '$' + $v.ToString('N0', $EnUS) }
  if ($v -ge 1) { return '$' + $v.ToString('N2', $EnUS) }
  if ($v -le 0) { return '$0' }
  $dec = [math]::Min(8, [int][math]::Ceiling(-[math]::Log10($v)) + 3)
  return '$' + $v.ToString('F' + $dec, $Inv)
}

# ─────────────────────────────── timer UI ───────────────────────────────

function New-WaveGeo([double]$amp, [double]$len, [double]$phase) {
  $sb = New-Object System.Text.StringBuilder
  [void]$sb.Append('M -260,240')
  for ($x = -260.0; $x -le 460.0; $x += 5.0) {
    $y = $amp * [math]::Sin(2.0 * [math]::PI * $x / $len + $phase)
    [void]$sb.Append(' L ').Append($x.ToString('0.##', $Inv)).Append(',').Append($y.ToString('0.##', $Inv))
  }
  [void]$sb.Append(' L 460,240 Z')
  $g = [System.Windows.Media.Geometry]::Parse($sb.ToString())
  $g.Freeze()
  return $g
}

function Set-Arc([double]$p) {
  if ($p -lt 0) { $p = 0 }
  if ($p -gt 1) { $p = 1 }
  $ui.WaveLayer.RenderTransform.Y = 182.0 - $p * 162.0
  if ($p -le 0.001) { $ui.Arc.Visibility = 'Hidden'; $ui.Knob.Visibility = 'Hidden'; return }
  $ui.Arc.Visibility = 'Visible'; $ui.Knob.Visibility = 'Visible'
  if ($p -gt 0.9999) { $p = 0.9999 }
  $r = 88.0; $cx = 100.0; $cy = 100.0
  $ang = (-90.0 + 360.0 * $p) * [math]::PI / 180.0
  $x = $cx + $r * [math]::Cos($ang)
  $y = $cy + $r * [math]::Sin($ang)
  $arcFig.StartPoint = New-Object System.Windows.Point $cx, ($cy - $r)
  $arcSeg.Point = New-Object System.Windows.Point $x, $y
  $arcSeg.IsLargeArc = ($p -gt 0.5)
  [System.Windows.Controls.Canvas]::SetLeft($ui.Knob, $x - 7)
  [System.Windows.Controls.Canvas]::SetTop($ui.Knob, $y - 7)
}

function Update-TimerUI {
  $t = Format-Time $S.remaining
  $ui.TimeText.Text = $t
  $ui.CapTime.Text = $t
  $p = 0.0
  if ($S.total -gt 0) { $p = $S.remaining / $S.total }
  Set-Arc $p
  $lbl = $ModeTheme[$S.mode].label
  if (-not $S.running -and $S.remaining -gt 0 -and $S.remaining -lt ($S.total - 0.5)) { $lbl = 'PAUSED' }
  $ui.ModeText.Text = $lbl
  $glyph = if ($S.running) { [string][char]0xE769 } else { [string][char]0xE768 }
  $ui.PlayBtn.Content = $glyph
  $ui.CapPlayBtn.Content = $glyph
  if ($script:notify) {
    $tip = 'Focus · ' + $ModeTheme[$S.mode].tray + ' ' + $t
    if (-not $S.running) { $tip += ' (paused)' }
    if ($tip -ne $script:lastTip) { $script:notify.Text = $tip; $script:lastTip = $tip }
  }
}

function Update-Dots {
  $filled = [int]$S.cycle % 4
  if ($S.mode -eq 'long' -and [int]$S.cycle -gt 0 -and $filled -eq 0) { $filled = 4 }
  $kids = $ui.Dots.Children
  for ($i = 0; $i -lt 4; $i++) {
    if ($i -lt $filled) { $kids[$i].Fill = $accent } else { $kids[$i].Fill = $dimBrush }
  }
}

function Update-Stats {
  $n = [int]$D.statsSessions
  if ($n -eq 0) { $ui.StatsText.Text = 'No sessions yet today'; return }
  $min = [int][math]::Floor([double]$D.statsFocusSec / 60)
  $h = [int][math]::Floor($min / 60); $m = $min % 60
  $t = if ($h -gt 0) { "${h}h ${m}m" } else { "${m}m" }
  $word = if ($n -eq 1) { 'session' } else { 'sessions' }
  $ui.StatsText.Text = "Today: $n $word · $t"
}

function Update-All { Update-TimerUI; Update-Dots; Update-Stats }

function Update-ModePills {
  $map = @{ ModeFocus = 'focus'; ModeShort = 'short'; ModeLong = 'long' }
  foreach ($k in $map.Keys) { if ($map[$k] -eq $S.mode) { $ui[$k].Tag = 'sel' } else { $ui[$k].Tag = $null } }
}

function Update-PresetPills {
  for ($i = 1; $i -le 4; $i++) { if ($i -eq [int]$D.preset) { $ui["Preset$i"].Tag = 'sel' } else { $ui["Preset$i"].Tag = $null } }
  if ([int]$D.preset -eq 0) { $ui.PresetC.Tag = 'sel' } else { $ui.PresetC.Tag = $null }
  $ui.CusFocus.Text = [string](Get-Minutes 'focus')
  $ui.CusShort.Text = [string](Get-Minutes 'short')
  $ui.CusLong.Text = [string](Get-Minutes 'long')
  $ui.PresetHint.Text = 'Long break comes after every 4 focus sessions. Tip: scroll on the timer to change one session.'
}

function Read-Minutes($box, [int]$fallback) {
  $v = 0
  if ([int]::TryParse($box.Text.Trim(), [ref]$v)) { return [math]::Min(240, [math]::Max(1, $v)) }
  return $fallback
}

function Apply-Custom {
  $f = Read-Minutes $ui.CusFocus (Get-Minutes 'focus')
  $s = Read-Minutes $ui.CusShort (Get-Minutes 'short')
  $l = Read-Minutes $ui.CusLong (Get-Minutes 'long')
  if ($f -eq (Get-Minutes 'focus') -and $s -eq (Get-Minutes 'short') -and $l -eq (Get-Minutes 'long')) { Update-PresetPills; return }
  $D.customFocus = $f; $D.customShort = $s; $D.customLong = $l; $D.preset = 0
  Update-PresetPills
  if (-not $S.running) { Set-Mode $S.mode }
  Save-Data
}

function Apply-Theme {
  $th = $ModeTheme[$S.mode]
  for ($i = 0; $i -lt 6; $i++) { $accent.GradientStops[$i].Color = C $th.accent[$i] }
  for ($i = 0; $i -lt 5; $i++) { $liquid.GradientStops[$i].Color = C $th.liquid[$i] }
  Set-Tint $ui.BlobA $th.a
  Set-Tint $ui.BlobB $th.b
  Set-Tint $ui.BlobC $th.c
  Set-Tint $ui.Halo $th.glow
  $glow = B $th.glow
  $ui.ModeDot.Fill = $glow
  $ui.CapDot.Fill = $glow
  try { $ui.Knob.Effect.Color = C $th.glow } catch {}
}

function Apply-Topmost {
  $window.Topmost = [bool]$D.topmost
  if ($D.topmost) { $ui.PinBtn.Content = [string][char]0xE840; $ui.PinBtn.Tag = 'on'; $ui.PinBtn.ToolTip = 'Unpin' }
  else { $ui.PinBtn.Content = [string][char]0xE718; $ui.PinBtn.Tag = $null; $ui.PinBtn.ToolTip = 'Always on top' }
}

function Apply-Collapsed {
  $ui.TabContent.Visibility = Vis (-not $D.collapsed)
  if ($D.collapsed) { $ui.CollapseBtn.Content = [string][char]0xE70D } else { $ui.CollapseBtn.Content = [string][char]0xE70E }
}

function Set-Tab([string]$tab) {
  $D.tab = $tab
  $map = @(@('tasks', 'TasksArea', 'TabTasks'), @('notes', 'NotesArea', 'TabNotes'))
  foreach ($p in $map) {
    $on = ($p[0] -eq $tab)
    $ui[$p[1]].Visibility = Vis $on
    if ($on) { $ui[$p[2]].Tag = 'sel' } else { $ui[$p[2]].Tag = $null }
  }
}

function Open-Tab([string]$tab) {
  Set-Tab $tab
  if ($D.collapsed) { $D.collapsed = $false; Apply-Collapsed }
  Mark-Dirty
}

function Update-Halo {
  $prop = [System.Windows.UIElement]::OpacityProperty
  if ($S.running) {
    if ($D.anim) { $ui.Halo.BeginAnimation($prop, (New-DA 0.12 0.4 2.6 -Reverse -Forever -Fps 20)) }
    else { $ui.Halo.BeginAnimation($prop, $null); $ui.Halo.Opacity = 0.25 }
  } else {
    $ui.Halo.BeginAnimation($prop, $null); $ui.Halo.Opacity = 0.08
  }
}

function Start-Pulse {
  $a = New-DA 0.1 0.95 0.45 -Reverse -Count 3 -Fps 30
  $a.Add_Completed({ Update-Halo })
  $ui.Halo.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $a)
}

function Set-Animations([bool]$on) {
  $angle = [System.Windows.Media.RotateTransform]::AngleProperty
  $tx = [System.Windows.Media.TranslateTransform]::XProperty
  $ty = [System.Windows.Media.TranslateTransform]::YProperty
  $ta = $ui.BlobA.RenderTransform; $tb = $ui.BlobB.RenderTransform; $tc = $ui.BlobC.RenderTransform
  $wf = $ui.WaveFront.RenderTransform; $wb = $ui.WaveBack.RenderTransform
  if ($on) {
    $metal.RelativeTransform.BeginAnimation($angle, (New-DA 0 360 14 -Forever -Linear -Fps 24))
    $accent.RelativeTransform.BeginAnimation($angle, (New-DA 360 0 9 -Forever -Linear -Fps 24))
    $liquid.RelativeTransform.BeginAnimation($angle, (New-DA 0 360 11 -Forever -Linear -Fps 24))
    $wf.BeginAnimation($tx, (New-DA 0 -100 3.2 -Forever -Linear -Fps 24))
    $wb.BeginAnimation($tx, (New-DA -130 0 4.8 -Forever -Linear -Fps 24))
    $ta.BeginAnimation($tx, (New-DA -20 60 11 -Reverse -Forever -Fps 20))
    $ta.BeginAnimation($ty, (New-DA -10 80 13 -Reverse -Forever -Fps 20))
    $tb.BeginAnimation($tx, (New-DA 20 -70 12 -Reverse -Forever -Fps 20))
    $tb.BeginAnimation($ty, (New-DA 10 -70 10 -Reverse -Forever -Fps 20))
    $tc.BeginAnimation($tx, (New-DA 0 -120 15 -Reverse -Forever -Fps 20))
    $tc.BeginAnimation($ty, (New-DA 0 140 17 -Reverse -Forever -Fps 20))
  } else {
    $metal.RelativeTransform.BeginAnimation($angle, $null)
    $accent.RelativeTransform.BeginAnimation($angle, $null)
    $liquid.RelativeTransform.BeginAnimation($angle, $null)
    $wf.BeginAnimation($tx, $null); $wb.BeginAnimation($tx, $null)
    foreach ($t in @($ta, $tb, $tc)) { $t.BeginAnimation($tx, $null); $t.BeginAnimation($ty, $null) }
  }
  Update-Halo
}

# ─────────────────────────────── tasks ───────────────────────────────

function Find-Task([string]$id) {
  foreach ($t in $D.tasks) { if ($t.id -eq $id) { return $t } }
  return $null
}

function Get-CurrentTask {
  if ($D.currentId) {
    $t = Find-Task $D.currentId
    if ($t -and -not $t.done) { return $t }
  }
  foreach ($x in $D.tasks) { if (-not $x.done) { return $x } }
  return $null
}

function Update-CurrentTaskText {
  $cur = Get-CurrentTask
  if ($cur) { $ui.CurrentTask.Text = '▸  ' + $cur.text; $ui.CurrentTask.Opacity = 0.9 }
  elseif ($D.tasks.Count -gt 0) { $ui.CurrentTask.Text = 'All tasks done ✓'; $ui.CurrentTask.Opacity = 0.6 }
  else { $ui.CurrentTask.Text = 'Add a task below ↓'; $ui.CurrentTask.Opacity = 0.45 }
}

function New-TaskRow($t, [bool]$isCur) {
  $row = New-Object System.Windows.Controls.Border
  $row.CornerRadius = New-Object System.Windows.CornerRadius 10
  $row.Padding = Th 8 7 4 7
  $row.Margin = Th 0 1 0 1
  if ($isCur) { $row.Background = $curRowBrush } else { $row.Background = $clearBrush }

  $g = New-Object System.Windows.Controls.Grid
  foreach ($w in @('Auto', '*', 'Auto', 'Auto')) {
    $cd = New-Object System.Windows.Controls.ColumnDefinition
    if ($w -eq '*') { $cd.Width = New-Object System.Windows.GridLength 1, ([System.Windows.GridUnitType]::Star) }
    else { $cd.Width = [System.Windows.GridLength]::Auto }
    $g.ColumnDefinitions.Add($cd)
  }

  $cb = New-Object System.Windows.Controls.CheckBox
  $cb.Style = $taskCheckStyle
  $cb.IsChecked = [bool]$t.done
  $cb.Tag = $t.id
  $cb.ToolTip = 'Mark as done'
  $cb.Add_Click({ Set-TaskDone ([string]$this.Tag) ([bool]$this.IsChecked) })
  [System.Windows.Controls.Grid]::SetColumn($cb, 0)
  [void]$g.Children.Add($cb)

  $tb = New-Object System.Windows.Controls.TextBlock
  $tb.Text = $t.text
  $tb.TextWrapping = [System.Windows.TextWrapping]::Wrap
  $tb.FontSize = 13
  $tb.Margin = Th 10 0 6 0
  $tb.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
  $tb.Cursor = [System.Windows.Input.Cursors]::Hand
  $tb.Tag = $t.id
  if ($t.done) { $tb.TextDecorations = [System.Windows.TextDecorations]::Strikethrough; $tb.Opacity = 0.45 }
  elseif ($isCur) { $tb.FontWeight = [System.Windows.FontWeights]::SemiBold }
  $tb.Add_MouseLeftButtonDown({ $_.Handled = $true; Select-Task ([string]$this.Tag) })
  [System.Windows.Controls.Grid]::SetColumn($tb, 1)
  [void]$g.Children.Add($tb)

  if ([int]$t.pomos -gt 0) {
    $pc = New-Object System.Windows.Controls.TextBlock
    $pc.Text = '×' + $t.pomos
    $pc.FontSize = 11
    $pc.Opacity = 0.5
    $pc.Margin = Th 0 0 4 0
    $pc.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
    $pc.ToolTip = 'Focus sessions spent on this task'
    [System.Windows.Controls.Grid]::SetColumn($pc, 2)
    [void]$g.Children.Add($pc)
  }

  $del = New-Object System.Windows.Controls.Button
  $del.Style = $iconBtnStyle
  $del.Content = [string][char]0xE711
  $del.FontSize = 10
  $del.Width = 24; $del.Height = 24
  $del.Visibility = [System.Windows.Visibility]::Hidden
  $del.Tag = $t.id
  $del.ToolTip = 'Delete'
  $del.Add_Click({ Remove-Task ([string]$this.Tag) })
  [System.Windows.Controls.Grid]::SetColumn($del, 3)
  [void]$g.Children.Add($del)

  $row.Child = $g
  $row.Tag = $del
  $row.Add_MouseEnter({
    $this.Tag.Visibility = [System.Windows.Visibility]::Visible
    if ([object]::ReferenceEquals($this.Background, $clearBrush)) { $this.Background = $hoverBrush }
  })
  $row.Add_MouseLeave({
    $this.Tag.Visibility = [System.Windows.Visibility]::Hidden
    if ([object]::ReferenceEquals($this.Background, $hoverBrush)) { $this.Background = $clearBrush }
  })
  return $row
}

function Render-Tasks {
  $panel = $ui.TasksPanel
  $panel.Children.Clear()
  $cur = Get-CurrentTask
  $curId = ''
  if ($cur) { $curId = $cur.id }
  $open = @($D.tasks | Where-Object { -not $_.done })
  $closed = @($D.tasks | Where-Object { $_.done })
  foreach ($t in ($open + $closed)) { [void]$panel.Children.Add((New-TaskRow $t ($t.id -eq $curId))) }
  if ($D.tasks.Count -gt 0) {
    $ui.TabTasks.Content = "TASKS  $($closed.Count)/$($D.tasks.Count)"
    $ui.EmptyText.Visibility = [System.Windows.Visibility]::Collapsed
  } else {
    $ui.TabTasks.Content = 'TASKS'
    $ui.EmptyText.Visibility = [System.Windows.Visibility]::Visible
  }
  Update-CurrentTaskText
}

function Add-Task {
  $txt = $ui.TaskInput.Text.Trim()
  if (-not $txt) { return }
  [void]$D.tasks.Add([pscustomobject]@{ id = [guid]::NewGuid().ToString('N').Substring(0, 10); text = $txt; done = $false; pomos = 0 })
  $ui.TaskInput.Text = ''
  Save-Data; Render-Tasks
}

function Set-TaskDone([string]$id, [bool]$done) {
  $t = Find-Task $id
  if ($t) { $t.done = $done }
  if ($done -and $D.currentId -eq $id) { $D.currentId = '' }
  Save-Data; Render-Tasks
}

function Select-Task([string]$id) {
  $t = Find-Task $id
  if (-not $t -or $t.done) { return }
  $D.currentId = $id
  Save-Data; Render-Tasks
}

function Remove-Task([string]$id) {
  for ($i = 0; $i -lt $D.tasks.Count; $i++) { if ($D.tasks[$i].id -eq $id) { $D.tasks.RemoveAt($i); break } }
  if ($D.currentId -eq $id) { $D.currentId = '' }
  Save-Data; Render-Tasks
}

function Clear-DoneTasks {
  for ($i = $D.tasks.Count - 1; $i -ge 0; $i--) { if ($D.tasks[$i].done) { $D.tasks.RemoveAt($i) } }
  Save-Data; Render-Tasks
}

# ─────────────────────────────── notes ───────────────────────────────

function Find-Note([string]$id) {
  foreach ($n in $D.notes) { if ($n.id -eq $id) { return $n } }
  return $null
}

function Get-NoteBg([int]$idx) {
  $tint = C $NoteColors[$idx % $NoteColors.Count]
  $dark = C '#FF12131F'
  $br = New-Object System.Windows.Media.LinearGradientBrush
  $br.StartPoint = New-Object System.Windows.Point 0, 0
  $br.EndPoint = New-Object System.Windows.Point 1, 1
  foreach ($st in @(@(0.0, 0.5, 0xE8), @(1.0, 0.8, 0xEE))) {
    $t = [double]$st[1]
    $c = [System.Windows.Media.Color]::FromArgb([byte]$st[2],
      [byte]($tint.R * (1 - $t) + $dark.R * $t), [byte]($tint.G * (1 - $t) + $dark.G * $t), [byte]($tint.B * (1 - $t) + $dark.B * $t))
    $gs = New-Object System.Windows.Media.GradientStop
    $gs.Color = $c; $gs.Offset = [double]$st[0]
    [void]$br.GradientStops.Add($gs)
  }
  $br.Freeze()
  return $br
}

function Apply-NoteLook($win, $n) {
  $win.FindName('NGlass').Background = Get-NoteBg ([int]$n.color)
  $win.FindName('NColorBtn').Background = B $NoteColors[[int]$n.color % $NoteColors.Count]
  $pin = $win.FindName('NPinBtn')
  if ($n.topmost) { $pin.Content = [string][char]0xE840; $pin.Tag = 'on' } else { $pin.Content = [string][char]0xE718; $pin.Tag = $null }
  $win.Topmost = [bool]$n.topmost
}

function Save-NoteGeom($win) {
  $n = Find-Note ([string]$win.Tag)
  if (-not $n) { return }
  $n.left = $win.Left; $n.top = $win.Top; $n.width = $win.ActualWidth; $n.height = $win.ActualHeight
  Mark-Dirty
}

function Update-NotesInfo {
  $c = $D.notes.Count
  if ($c -gt 0) { $ui.ShowStickiesBtn.Content = "Show all ($c)"; $ui.ShowStickiesBtn.Visibility = 'Visible' }
  else { $ui.ShowStickiesBtn.Visibility = 'Collapsed' }
  $ui.TabNotes.Content = if ($c -gt 0) { "NOTES  $c" } else { 'NOTES' }
}

function Show-Sticky($n) {
  if ($Stickies.ContainsKey($n.id)) { $w0 = $Stickies[$n.id]; $w0.Show(); [void]$w0.Activate(); return }
  $w = [System.Windows.Markup.XamlReader]::Parse($NoteXaml)
  $w.Tag = $n.id
  $w.Width = [math]::Max(190.0, [double]$n.width)
  $w.Height = [math]::Max(150.0, [double]$n.height)
  $wa = [System.Windows.SystemParameters]::WorkArea
  $l = $wa.Left + 40; $t = $wa.Top + 60
  if ($null -ne $n.left) { $l = [double]$n.left }
  if ($null -ne $n.top) { $t = [double]$n.top }
  $vl = [System.Windows.SystemParameters]::VirtualScreenLeft; $vt = [System.Windows.SystemParameters]::VirtualScreenTop
  $vw = [System.Windows.SystemParameters]::VirtualScreenWidth; $vh = [System.Windows.SystemParameters]::VirtualScreenHeight
  if ($l -lt ($vl - 100) -or $l -gt ($vl + $vw - 120) -or $t -lt ($vt - 20) -or $t -gt ($vt + $vh - 100)) { $l = $wa.Left + 40; $t = $wa.Top + 60 }
  $w.Left = $l; $w.Top = $t
  Apply-NoteLook $w $n

  $txt = $w.FindName('NText')
  $txt.Text = [string]$n.text
  $w.FindName('NPlaceholder').Visibility = if ($txt.Text.Length -gt 0) { 'Hidden' } else { 'Visible' }
  $created = [datetime]::Now
  try { if ($n.created) { $created = [datetime]::Parse([string]$n.created, $Inv, [System.Globalization.DateTimeStyles]::RoundtripKind) } } catch {}
  $w.FindName('NDate').Text = $created.ToString('MMM d', $EnUS)

  $w.Add_MouseLeftButtonDown({
    if ($_.ButtonState -eq [System.Windows.Input.MouseButtonState]::Pressed) {
      try { $this.DragMove() } catch {}
      Save-NoteGeom $this
    }
  })
  $w.Add_Closing({
    if (-not $script:quitting -and $Stickies.ContainsKey([string]$this.Tag)) { $_.Cancel = $true; $this.Hide() }
  })
  $txt.Add_TextChanged({
    $win = [System.Windows.Window]::GetWindow($this)
    $nn = Find-Note ([string]$win.Tag)
    if ($nn) { $nn.text = $this.Text; Mark-Dirty }
    $win.FindName('NPlaceholder').Visibility = if ($this.Text.Length -gt 0) { 'Hidden' } else { 'Visible' }
  })
  $grip = $w.FindName('NGrip')
  $grip.Add_DragDelta({
    $win = [System.Windows.Window]::GetWindow($this)
    $nw = $win.Width + $_.HorizontalChange
    $nh = $win.Height + $_.VerticalChange
    if ($nw -ge $win.MinWidth) { $win.Width = $nw }
    if ($nh -ge $win.MinHeight) { $win.Height = $nh }
  })
  $grip.Add_DragCompleted({ Save-NoteGeom ([System.Windows.Window]::GetWindow($this)) })
  $w.FindName('NColorBtn').Add_Click({
    $win = [System.Windows.Window]::GetWindow($this)
    $nn = Find-Note ([string]$win.Tag)
    if ($nn) { $nn.color = ([int]$nn.color + 1) % $NoteColors.Count; Apply-NoteLook $win $nn; Mark-Dirty }
  })
  $w.FindName('NPinBtn').Add_Click({
    $win = [System.Windows.Window]::GetWindow($this)
    $nn = Find-Note ([string]$win.Tag)
    if ($nn) { $nn.topmost = -not [bool]$nn.topmost; Apply-NoteLook $win $nn; Mark-Dirty }
  })
  $w.FindName('NNewBtn').Add_Click({ New-Note '' ([System.Windows.Window]::GetWindow($this)) })
  $w.FindName('NDelBtn').Add_Click({
    $win = [System.Windows.Window]::GetWindow($this)
    $nn = Find-Note ([string]$win.Tag)
    if ($nn -and ([string]$nn.text).Trim().Length -gt 0) {
      $win.FindName('NHeaderMain').Visibility = 'Collapsed'
      $win.FindName('NConfirm').Visibility = 'Visible'
      return
    }
    Remove-Note ([string]$win.Tag)
  })
  $w.FindName('NConfirmYes').Add_Click({ Remove-Note ([string]([System.Windows.Window]::GetWindow($this)).Tag) })
  $w.FindName('NConfirmNo').Add_Click({
    $win = [System.Windows.Window]::GetWindow($this)
    $win.FindName('NConfirm').Visibility = 'Collapsed'
    $win.FindName('NHeaderMain').Visibility = 'Visible'
  })

  $Stickies[$n.id] = $w
  $w.Show()
}

function New-Note([string]$text, $near) {
  if (-not $near) { $near = $window }
  $wa = [System.Windows.SystemParameters]::WorkArea
  $k = $D.notes.Count % 6
  $l = $near.Left - 290 + 14
  if ($l -lt $wa.Left) { $l = $near.Left + $near.ActualWidth - 14 }
  if ($l + 270 -gt $wa.Right) { $l = $near.Left + 30 }
  $t = [math]::Min($wa.Bottom - 260, $near.Top + 40 + 26 * $k)
  $n = [pscustomobject]@{
    id = [guid]::NewGuid().ToString('N').Substring(0, 10); text = $text; left = [double]$l; top = [double]$t
    width = 270.0; height = 250.0; color = ($D.notes.Count % $NoteColors.Count); topmost = $false
    created = [datetime]::Now.ToString('o')
  }
  [void]$D.notes.Add($n)
  Show-Sticky $n
  try { $Stickies[$n.id].FindName('NText').Focus() | Out-Null } catch {}
  Update-NotesInfo
  Save-Data
}

function Remove-Note([string]$id) {
  for ($i = 0; $i -lt $D.notes.Count; $i++) { if ($D.notes[$i].id -eq $id) { $D.notes.RemoveAt($i); break } }
  if ($Stickies.ContainsKey($id)) {
    $w = $Stickies[$id]
    $Stickies.Remove($id)
    try { $w.Close() } catch {}
  }
  Update-NotesInfo
  Save-Data
}

function Show-AllStickies {
  foreach ($n in @($D.notes)) { Show-Sticky $n }
}

# ─────────────────────────────── weather icons ───────────────────────────────
# Vector icons on a 24x24 grid, filled with metal gradients.

function GEll([double]$cx, [double]$cy, [double]$rx, [double]$ry) {
  New-Object System.Windows.Media.EllipseGeometry (New-Object System.Windows.Point $cx, $cy), $rx, $ry
}

function GRect([double]$x, [double]$y, [double]$w, [double]$h, [double]$r, [double]$ang = 0) {
  $g = New-Object System.Windows.Media.RectangleGeometry (New-Object System.Windows.Rect $x, $y, $w, $h), $r, $r
  if ($ang -ne 0) { $g.Transform = New-Object System.Windows.Media.RotateTransform $ang, ($x + $w / 2), ($y + $h / 2) }
  return $g
}

function GGroup([object[]]$parts) {
  $gg = New-Object System.Windows.Media.GeometryGroup
  $gg.FillRule = [System.Windows.Media.FillRule]::Nonzero
  foreach ($p in $parts) { $gg.Children.Add($p) }
  return $gg
}

function GUnion([object[]]$parts) {
  $acc = $parts[0]
  for ($i = 1; $i -lt $parts.Count; $i++) {
    $acc = New-Object System.Windows.Media.CombinedGeometry ([System.Windows.Media.GeometryCombineMode]::Union), $acc, $parts[$i]
  }
  return $acc
}

function Get-SunGeo([double]$cx, [double]$cy, [double]$r, [double]$gap, [double]$len, [double]$w) {
  $parts = @(GEll $cx $cy $r $r)
  for ($k = 0; $k -lt 8; $k++) {
    $ray = New-Object System.Windows.Media.RectangleGeometry (New-Object System.Windows.Rect ($cx - $w / 2), ($cy - $r - $gap - $len), $w, $len), ($w / 2), ($w / 2)
    $ray.Transform = New-Object System.Windows.Media.RotateTransform ($k * 45), $cx, $cy
    $parts += $ray
  }
  return (GGroup $parts)
}

function Get-MoonGeo([double]$cx, [double]$cy, [double]$r) {
  $outer = GEll $cx $cy $r $r
  $cut = GEll ($cx + $r * 0.62) ($cy - $r * 0.42) ($r * 0.82) ($r * 0.82)
  New-Object System.Windows.Media.CombinedGeometry ([System.Windows.Media.GeometryCombineMode]::Exclude), $outer, $cut
}

function Get-CloudGeo([double]$s, [double]$dx, [double]$dy) {
  $g = GUnion @((GEll 8.5 14.5 4.5 4.5), (GEll 14 11 6 6), (GEll 19 15 3.8 3.8), (GRect 4.5 14.5 18.3 4.5 2.25))
  $tg = New-Object System.Windows.Media.TransformGroup
  $tg.Children.Add((New-Object System.Windows.Media.ScaleTransform $s, $s))
  $tg.Children.Add((New-Object System.Windows.Media.TranslateTransform $dx, $dy))
  $g.Transform = $tg
  return $g
}

function Get-DropsGeo([double]$len) {
  GGroup @((GRect 7.2 16.5 1.7 $len 0.85 18), (GRect 11.7 16.5 1.7 $len 0.85 18), (GRect 16.2 16.5 1.7 $len 0.85 18))
}

function Get-SnowGeo {
  GGroup @((GEll 7.5 18 1.25 1.25), (GEll 12 19.4 1.25 1.25), (GEll 16.5 18 1.25 1.25), (GEll 9.7 22 1.25 1.25), (GEll 14.3 22 1.25 1.25))
}

function Get-BoltGeo { [System.Windows.Media.Geometry]::Parse('M13.4,13 L9,19.3 L12.2,19.3 L10.6,23.6 L15.8,16.6 L12.6,16.6 L14.6,13 Z') }

function Get-FogGeo {
  GGroup @((GRect 3 6.5 18 2.2 1.1), (GRect 5.5 10.7 15 2.2 1.1), (GRect 3 14.9 18 2.2 1.1), (GRect 7 19.1 11 2.2 1.1))
}

function Add-Shape($canvas, $geo, $brush, [bool]$shadow) {
  $p = New-Object System.Windows.Shapes.Path
  $p.Data = $geo
  $p.Fill = $brush
  if ($shadow) { $p.Effect = $wxShadow }
  [void]$canvas.Children.Add($p)
}

function New-WxIcon([string]$kind, [bool]$day, [double]$size) {
  $cv = New-Object System.Windows.Controls.Canvas
  $cv.Width = 24; $cv.Height = 24
  switch ($kind) {
    'clear' {
      if ($day) { Add-Shape $cv (Get-SunGeo 12 12 4.8 1.9 3.0 1.8) $wxBr.sun $false }
      else { Add-Shape $cv (Get-MoonGeo 11.5 12.5 8) $wxBr.moon $false }
    }
    'partly' {
      if ($day) { Add-Shape $cv (Get-SunGeo 8.5 8.5 3.4 1.4 2.2 1.5) $wxBr.sun $false }
      else { Add-Shape $cv (Get-MoonGeo 8.5 8.5 5.5) $wxBr.moon $false }
      Add-Shape $cv (Get-CloudGeo 0.78 5 5) $wxBr.cloud $true
    }
    'fog' { Add-Shape $cv (Get-FogGeo) $wxBr.fog $false }
    'drizzle' {
      Add-Shape $cv (Get-CloudGeo 1 -0.5 -4) $wxBr.cloud $true
      Add-Shape $cv (Get-DropsGeo 3) $wxBr.drop $false
    }
    'rain' {
      Add-Shape $cv (Get-CloudGeo 1 -0.5 -4) $wxBr.cloud $true
      Add-Shape $cv (Get-DropsGeo 5) $wxBr.drop $false
    }
    'snow' {
      Add-Shape $cv (Get-CloudGeo 1 -0.5 -4) $wxBr.cloud $true
      Add-Shape $cv (Get-SnowGeo) $wxBr.snow $true
    }
    'thunder' {
      Add-Shape $cv (Get-CloudGeo 1 -0.5 -4) $wxBr.cloud $true
      Add-Shape $cv (Get-BoltGeo) $wxBr.bolt $false
    }
    default { Add-Shape $cv (Get-CloudGeo 1 -0.5 0) $wxBr.cloud $true }
  }
  $vb = New-Object System.Windows.Controls.Viewbox
  $vb.Width = $size; $vb.Height = $size
  $vb.Child = $cv
  return $vb
}

function Get-WxInfo([int]$code, [bool]$day) {
  if ($code -eq 0 -and $day) { return @('clear', 'Sunny') }
  $e = $WxMap[$code]
  if (-not $e) { $e = @('cloudy', 'Cloudy') }
  return $e
}

# ─────────────────────────────── network ───────────────────────────────
# Downloads run as background Tasks that are polled from the UI timer (no cross-thread callbacks).

function Start-Fetch([string]$ch, [string]$url, [string]$stage) {
  Stop-Fetch $ch
  $c = $Net[$ch]
  $wc = New-Object System.Net.WebClient
  $wc.Encoding = [System.Text.Encoding]::UTF8
  $wc.Headers.Add('User-Agent', 'FocusWidget/2.2 (Windows desktop widget)')
  $c.client = $wc
  $c.stage = $stage
  $c.started = [datetime]::Now
  $c.task = $wc.DownloadStringTaskAsync([uri]$url)
}

function Stop-Fetch([string]$ch) {
  $c = $Net[$ch]
  if ($c.client) { try { $c.client.CancelAsync() } catch {}; try { $c.client.Dispose() } catch {} }
  $c.task = $null; $c.client = $null
}

function Test-FetchBusy([string]$ch) { return ($null -ne $Net[$ch].task) }

function Receive-Fetch([string]$ch) {
  # returns $null while running, otherwise @{ stage; ok; body }
  $c = $Net[$ch]
  if (-not $c.task) { return $null }
  if (-not $c.task.IsCompleted) {
    if (([datetime]::Now - $c.started).TotalSeconds -gt 25) { try { $c.client.CancelAsync() } catch {} }
    return $null
  }
  $t = $c.task; $stage = $c.stage
  $c.task = $null
  try { $c.client.Dispose() } catch {}
  $c.client = $null
  if ($t.Status -eq [System.Threading.Tasks.TaskStatus]::RanToCompletion) { return @{ stage = $stage; ok = $true; body = $t.Result } }
  $why = 'cancelled / timed out'
  if ($t.Exception) { $why = $t.Exception.GetBaseException().Message }
  Write-Log "Request failed ($ch/$stage): $why"
  return @{ stage = $stage; ok = $false; body = $null }
}

# ─────────────────────────────── weather ───────────────────────────────

function Get-ForecastUrl {
  $lat = ([double]$D.wxLat).ToString('0.####', $Inv)
  $lon = ([double]$D.wxLon).ToString('0.####', $Inv)
  $u = "https://api.open-meteo.com/v1/forecast?latitude=$lat&longitude=$lon" +
       '&current=temperature_2m,apparent_temperature,weather_code,is_day,relative_humidity_2m,wind_speed_10m' +
       '&hourly=temperature_2m,weather_code,is_day,precipitation_probability' +
       '&daily=weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max' +
       '&timezone=auto&forecast_days=6'
  if ($D.wxUnitF) { $u += '&temperature_unit=fahrenheit&wind_speed_unit=mph' }
  return $u
}

function Start-WxUpdate {
  if (($D.wxAuto -and -not $W.locChecked) -or $null -eq $D.wxLat -or $null -eq $D.wxLon) {
    Start-Fetch 'wx' 'https://ipapi.co/json/' 'ip1'; return
  }
  Start-Fetch 'wx' (Get-ForecastUrl) 'wx'
}

function Set-WxStatus([string]$desc, [string]$place) {
  if ($W.data) { return }   # keep showing the last known weather
  $ui.WxDesc.Text = $desc
  $ui.WxPlace.Text = $place
}

function Update-CityHint {
  if ($null -eq $D.wxLat) { $ui.CityHint.Text = 'Location not set yet.'; return }
  $src = if ($D.wxAuto) { ' (auto-detected from your IP)' } else { '' }
  $ui.CityHint.Text = 'Location: ' + $D.wxPlace + $src
}

function Complete-WxFetch([string]$stage, [string]$body) {
  $j = $body | ConvertFrom-Json
  switch ($stage) {
    { $_ -in 'ip1', 'ip2' } {
      if ($null -eq $j.latitude -or $null -eq $j.longitude -or $j.success -eq $false) { throw "No location in $stage response" }
      $D.wxLat = [double]$j.latitude; $D.wxLon = [double]$j.longitude
      $place = [string]$j.city
      if ($j.country_code) { $place = if ($place) { "$place, $($j.country_code)" } else { [string]$j.country_code } }
      $D.wxPlace = $place
      $W.locChecked = $true
      Save-Data; Update-CityHint
      Start-Fetch 'wx' (Get-ForecastUrl) 'wx'
    }
    'geo' {
      $r = @($j.results)
      if ($r.Count -eq 0 -or $null -eq $r[0]) {
        $ui.CityHint.Text = "Couldn't find `"$($W.query)`". Try another spelling."
        return
      }
      $x = $r[0]
      $D.wxLat = [double]$x.latitude; $D.wxLon = [double]$x.longitude
      $D.wxPlace = if ($x.country_code) { "$($x.name), $($x.country_code)" } else { [string]$x.name }
      $D.wxAuto = $false
      $W.locChecked = $true
      $ui.CityInput.Text = ''
      Save-Data; Update-CityHint
      Start-Fetch 'wx' (Get-ForecastUrl) 'wx'
    }
    'wx' {
      if ($null -eq $j.current) { throw 'Unexpected forecast response' }
      $W.data = $j
      $W.fetched = [datetime]::Now
      $W.fails = 0
      $W.next = [datetime]::Now.AddMinutes(15)
      try { [System.IO.File]::WriteAllText($WxCache, $body, (New-Object System.Text.UTF8Encoding($false))) } catch {}
      Render-Weather
    }
  }
}

function Fail-WxFetch([string]$stage) {
  switch ($stage) {
    'ip1' { Start-Fetch 'wx' 'https://ipwho.is/' 'ip2' }
    'ip2' {
      $W.locChecked = $true
      if ($null -ne $D.wxLat) { Start-Fetch 'wx' (Get-ForecastUrl) 'wx' }
      else {
        Set-WxStatus 'Weather' 'Set your city in Settings'
        $ui.CityHint.Text = "Couldn't detect your location — type your city above."
        $W.next = [datetime]::Now.AddMinutes(10)
      }
    }
    'geo' { $ui.CityHint.Text = 'Search failed — check your internet connection.' }
    default {
      $W.fails = [int]$W.fails + 1
      $delay = @(2, 5, 10, 15)[[math]::Min(3, $W.fails - 1)]
      $W.next = [datetime]::Now.AddMinutes($delay)
      Set-WxStatus 'Weather unavailable' "Retrying in $delay min"
    }
  }
}

function Update-WeatherNet {
  if (-not $D.wxShow) { return }
  if (Test-FetchBusy 'wx') {
    $r = Receive-Fetch 'wx'
    if ($null -eq $r) { return }
    if ($r.ok) { try { Complete-WxFetch $r.stage $r.body } catch { Write-Log $_; Fail-WxFetch $r.stage } }
    else { Fail-WxFetch $r.stage }
    return
  }
  if ([datetime]::Now -ge $W.next) {
    $W.next = [datetime]::Now.AddMinutes(1)   # safety net; the real schedule is set when a fetch ends
    Start-WxUpdate
  }
}

function New-WxItem([string]$label, [string]$kind, [bool]$day, [string]$main, [string]$sub, [bool]$rain, [string]$tip) {
  $sp = New-Object System.Windows.Controls.StackPanel
  $sp.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Center
  $sp.Background = $clearBrush
  $sp.ToolTip = $tip

  $a = New-Object System.Windows.Controls.TextBlock
  $a.Text = $label; $a.FontSize = 11; $a.Opacity = 0.55
  $a.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Center
  [void]$sp.Children.Add($a)

  $ic = New-WxIcon $kind $day 24
  $ic.Margin = Th 0 5 0 4
  $ic.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Center
  [void]$sp.Children.Add($ic)

  $b = New-Object System.Windows.Controls.TextBlock
  $b.Text = $main; $b.FontSize = 13; $b.FontWeight = [System.Windows.FontWeights]::SemiBold
  $b.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Center
  [void]$sp.Children.Add($b)

  $c = New-Object System.Windows.Controls.TextBlock
  $c.Text = $sub; $c.FontSize = 10.5
  $c.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Center
  if ($rain) { $c.Foreground = $rainTextBrush } else { $c.Opacity = 0.45 }
  [void]$sp.Children.Add($c)
  return $sp
}

function Update-WxTabs {
  if ($D.wxView -eq 'daily') { $ui.WxDailyTab.Tag = 'sel'; $ui.WxHourlyTab.Tag = $null }
  else { $ui.WxHourlyTab.Tag = 'sel'; $ui.WxDailyTab.Tag = $null }
}

function Apply-WxCompact {
  $ui.WxDetails.Visibility = Vis (-not $D.wxCompact)
  if ($D.wxCompact) { $ui.WxCollapseBtn.Content = [string][char]0xE70D; $ui.WxCollapseBtn.ToolTip = 'Expand weather' }
  else { $ui.WxCollapseBtn.Content = [string][char]0xE70E; $ui.WxCollapseBtn.ToolTip = 'Collapse weather' }
}

function Render-Weather {
  if ($D.wxPlace) { $ui.WxPlace.Text = $D.wxPlace }
  if (-not $W.data) { Update-Capsule; return }
  $j = $W.data
  $cur = $j.current
  $day = ([int]$cur.is_day -eq 1)
  $info = Get-WxInfo ([int]$cur.weather_code) $day

  $ui.WxTemp.Text = Format-Temp $cur.temperature_2m
  $ui.WxDesc.Text = $info[1]
  $ui.WxIconNow.Children.Clear()
  [void]$ui.WxIconNow.Children.Add((New-WxIcon $info[0] $day 44))
  $ui.CapWxIcon.Children.Clear()
  [void]$ui.CapWxIcon.Children.Add((New-WxIcon $info[0] $day 18))
  $ui.CapWxTemp.Text = Format-Temp $cur.temperature_2m

  $hi = $null; $lo = $null
  try { $hi = @($j.daily.temperature_2m_max)[0]; $lo = @($j.daily.temperature_2m_min)[0] } catch {}
  $windUnit = if ($D.wxUnitF) { 'mph' } else { 'km/h' }
  $wind = [int][math]::Round([double]$cur.wind_speed_10m)
  $ui.WxMeta.Text = 'H ' + (Format-Temp $hi) + '  ·  L ' + (Format-Temp $lo) + '  ·  Feels ' + (Format-Temp $cur.apparent_temperature) + "  ·  Wind $wind $windUnit"
  $ui.WeatherCard.ToolTip = "Humidity $([int]$cur.relative_humidity_2m)%`nUpdated $(Format-Clock $W.fetched)`nWeather data by Open-Meteo.com"

  $ui.WxStrip.Children.Clear()
  if ($D.wxView -eq 'daily') {
    $dates = @($j.daily.time); $codes = @($j.daily.weather_code)
    $mx = @($j.daily.temperature_2m_max); $mn = @($j.daily.temperature_2m_min); $pp = @($j.daily.precipitation_probability_max)
    $n = [math]::Min(5, $dates.Count)
    for ($i = 0; $i -lt $n; $i++) {
      $lbl = if ($i -eq 0) { 'Today' } else { [datetime]::ParseExact([string]$dates[$i], 'yyyy-MM-dd', $Inv).ToString('ddd', $EnUS) }
      $inf = Get-WxInfo ([int]$codes[$i]) $true
      $tip = $inf[1] + ' · H ' + (Format-Temp $mx[$i]) + ' · L ' + (Format-Temp $mn[$i])
      if ($i -lt $pp.Count -and $null -ne $pp[$i]) { $tip += " · $([int]$pp[$i])% chance of precipitation" }
      [void]$ui.WxStrip.Children.Add((New-WxItem $lbl $inf[0] $true (Format-Temp $mx[$i]) (Format-Temp $mn[$i]) $false $tip))
    }
  } else {
    $times = @($j.hourly.time); $temps = @($j.hourly.temperature_2m); $codes = @($j.hourly.weather_code)
    $isd = @($j.hourly.is_day); $pp = @($j.hourly.precipitation_probability)
    $off = 0
    try { $off = [int]$j.utc_offset_seconds } catch {}
    $key = [datetime]::UtcNow.AddSeconds($off).ToString("yyyy-MM-dd'T'HH", $Inv)
    $idx = 0
    for ($i = 0; $i -lt $times.Count; $i++) {
      $ts = [string]$times[$i]
      if ($ts.Length -ge 13 -and [string]::CompareOrdinal($ts.Substring(0, 13), $key) -ge 0) { $idx = $i; break }
    }
    for ($k = 1; $k -le 6; $k++) {
      $i = $idx + $k
      if ($i -ge $times.Count) { break }
      $t = [datetime]::ParseExact([string]$times[$i], "yyyy-MM-dd'T'HH:mm", $Inv)
      $lbl = if ($Use12h) { $t.ToString('htt', $EnUS) } else { $t.ToString('HH:mm', $Inv) }
      $dh = ($i -lt $isd.Count -and [int]$isd[$i] -eq 1)
      $inf = Get-WxInfo ([int]$codes[$i]) $dh
      $p = 0
      if ($i -lt $pp.Count -and $null -ne $pp[$i]) { $p = [int]$pp[$i] }
      $sub = if ($p -ge 20) { "$p%" } else { $NbSp }
      $tip = $inf[1]
      if ($p -gt 0) { $tip += " · $p% chance of precipitation" }
      [void]$ui.WxStrip.Children.Add((New-WxItem $lbl $inf[0] $dh (Format-Temp $temps[$i]) $sub ($p -ge 20) $tip))
    }
  }
  $ui.WxStrip.Columns = [math]::Max(1, $ui.WxStrip.Children.Count)
  Update-Capsule
}

function Apply-WeatherVisible {
  $ui.WeatherCard.Visibility = Vis ([bool]$D.wxShow)
  Update-Capsule
}

function Find-City {
  $q = $ui.CityInput.Text.Trim()
  if (-not $q) { return }
  $W.query = $q
  $ui.CityHint.Text = 'Searching…'
  Start-Fetch 'wx' ('https://geocoding-api.open-meteo.com/v1/search?count=1&language=en&format=json&name=' + [uri]::EscapeDataString($q)) 'geo'
}

# ─────────────────────────────── crypto ───────────────────────────────

function Get-CoinList {
  $list = New-Object System.Collections.ArrayList
  foreach ($c in ([string]$D.cxCoins -split '[,;\s]+')) {
    $s = ($c.Trim().ToUpperInvariant() -replace '[^A-Z0-9]', '')
    if ($s -and -not $list.Contains($s) -and $list.Count -lt 4) { [void]$list.Add($s) }
  }
  return , $list.ToArray()
}

function Start-CryptoUpdate {
  $coins = Get-CoinList
  if ($coins.Count -eq 0) { $X.data = $null; Render-Crypto 'Add coins in Settings'; $X.next = [datetime]::Now.AddMinutes(5); return }
  if ($X.src -eq 'cg') {
    $ids = @($coins | ForEach-Object { $CgIds[$_] } | Where-Object { $_ })
    if ($ids.Count -gt 0) {
      Start-Fetch 'cx' ('https://api.coingecko.com/api/v3/simple/price?vs_currencies=usd&include_24hr_change=true&ids=' + ($ids -join ',')) 'cg'
      return
    }
    $X.src = 'binance'
  }
  $arr = '[' + (($coins | ForEach-Object { '"' + $_ + 'USDT"' }) -join ',') + ']'
  Start-Fetch 'cx' ('https://api.binance.com/api/v3/ticker/24hr?symbols=' + [uri]::EscapeDataString($arr)) 'binance'
}

function Complete-CryptoFetch([string]$stage, [string]$body) {
  $coins = Get-CoinList
  $j = $body | ConvertFrom-Json
  $list = New-Object System.Collections.ArrayList
  if ($stage -eq 'binance') {
    $map = @{}
    foreach ($r in $j) { if ($r.symbol) { $map[[string]$r.symbol] = $r } }
    foreach ($c in $coins) {
      $r = $map[$c + 'USDT']
      if ($r) {
        [void]$list.Add([pscustomobject]@{ sym = $c; price = [double]::Parse([string]$r.lastPrice, $Inv); chg = [double]::Parse([string]$r.priceChangePercent, $Inv) })
      }
    }
  } else {
    foreach ($c in $coins) {
      $id = $CgIds[$c]
      if (-not $id) { continue }
      $o = $j.$id
      if ($o -and $null -ne $o.usd) {
        $chg = 0.0
        if ($null -ne $o.usd_24h_change) { $chg = [double]$o.usd_24h_change }
        [void]$list.Add([pscustomobject]@{ sym = $c; price = [double]$o.usd; chg = $chg })
      }
    }
  }
  if ($list.Count -eq 0) { throw 'No prices in response' }
  $X.data = $list.ToArray()
  $X.fetched = [datetime]::Now
  $X.fails = 0
  $X.next = [datetime]::Now.AddSeconds(60)
  Render-Crypto
}

function Update-CryptoNet {
  if (-not $D.cxShow) { return }
  if (Test-FetchBusy 'cx') {
    $r = Receive-Fetch 'cx'
    if ($null -eq $r) { return }
    $ok = $false
    if ($r.ok) { try { Complete-CryptoFetch $r.stage $r.body; $ok = $true } catch { Write-Log $_ } }
    if (-not $ok) {
      $X.fails = [int]$X.fails + 1
      if ($r.stage -eq 'binance') { $X.src = 'cg' } else { $X.src = 'binance' }
      if ($X.fails -le 1) { $X.next = [datetime]::Now } else { $X.next = [datetime]::Now.AddMinutes([math]::Min(5, $X.fails)) }
      if (-not $X.data) { Render-Crypto 'Prices unavailable — retrying…' }
    }
    return
  }
  if ([datetime]::Now -ge $X.next) {
    $X.next = [datetime]::Now.AddSeconds(30)
    Start-CryptoUpdate
  }
}

function Render-Crypto([string]$message) {
  $g = $ui.CryptoGrid
  $g.Children.Clear()
  if (-not $X.data) {
    $tb = New-Object System.Windows.Controls.TextBlock
    $tb.Text = if ($message) { $message } else { 'Loading prices…' }
    $tb.FontSize = 11.5; $tb.Opacity = 0.5
    $tb.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Center
    [void]$g.Children.Add($tb)
    $g.Columns = 1
    return
  }
  foreach ($c in $X.data) {
    $sp = New-Object System.Windows.Controls.StackPanel
    $sp.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Center
    $top = New-Object System.Windows.Controls.TextBlock
    $top.FontSize = 10.5
    $top.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Center
    $r1 = New-Object System.Windows.Documents.Run ([string]$c.sym)
    $r1.Foreground = $dimTextBrush
    $r1.FontWeight = [System.Windows.FontWeights]::SemiBold
    $up = ([double]$c.chg -ge 0)
    $arrow = if ($up) { ' ▲' } else { ' ▼' }
    $r2 = New-Object System.Windows.Documents.Run ($arrow + [math]::Abs([double]$c.chg).ToString('0.0', $Inv) + '%')
    $r2.Foreground = if ($up) { $upBrush } else { $downBrush }
    $top.Inlines.Add($r1)
    $top.Inlines.Add($r2)
    $price = New-Object System.Windows.Controls.TextBlock
    $price.Text = Format-Price ([double]$c.price)
    $price.FontSize = 13; $price.FontWeight = [System.Windows.FontWeights]::SemiBold
    $price.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Center
    [void]$sp.Children.Add($top)
    [void]$sp.Children.Add($price)
    [void]$g.Children.Add($sp)
  }
  $g.Columns = [math]::Max(1, $g.Children.Count)
  $srcName = if ($X.src -eq 'cg') { 'CoinGecko' } else { 'Binance' }
  $ui.CryptoBar.ToolTip = "USD prices, 24h change · $srcName · updated $(Format-Clock $X.fetched)"
}

function Apply-CryptoVisible { $ui.CryptoBar.Visibility = Vis ([bool]$D.cxShow) }

function Apply-Coins {
  $txt = $ui.CoinsInput.Text.Trim()
  if (-not $txt) { return }
  $D.cxCoins = $txt
  $ui.CoinsInput.Text = ''
  $ui.CoinsHint.Text = 'Showing: ' + ((Get-CoinList) -join ', ')
  $X.data = $null; $X.fails = 0; $X.src = 'binance'
  Stop-Fetch 'cx'
  Render-Crypto
  $X.next = [datetime]::Now
  Save-Data
}

# ─────────────────────────────── media (what's playing in Windows) ───────────────────────────────

function ConvertTo-NetTask($op, [type]$resultType) {
  $script:AsTaskOp.MakeGenericMethod($resultType).Invoke($null, @($op))
}

function Initialize-Media {
  try {
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    $null = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager, Windows.Media.Control, ContentType = WindowsRuntime]
    $null = [Windows.Storage.Streams.IRandomAccessStreamWithContentType, Windows.Storage.Streams, ContentType = WindowsRuntime]
    $script:AsTaskOp = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
      $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
    } | Select-Object -First 1
    $M.mgrTask = ConvertTo-NetTask ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager]::RequestAsync()) ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager])
    $M.ok = $true
  } catch {
    Write-Log "Media controls unavailable: $($_.Exception.Message)"
    $M.ok = $false
  }
}

function Get-AppName([string]$aumid) {
  $a = $aumid.ToLowerInvariant()
  if ($a -match 'spotify') { return 'Spotify' }
  if ($a -match 'chrome') { return 'Chrome' }
  if ($a -match 'msedge') { return 'Edge' }
  if ($a -match 'firefox|308046b0af4a39cb') { return 'Firefox' }
  if ($a -match 'opera') { return 'Opera' }
  if ($a -match 'brave') { return 'Brave' }
  if ($a -match 'yandex') { return 'Yandex' }
  if ($a -match 'zunemusic|mediaplayer') { return 'Media Player' }
  if ($a -match 'applemusic|apple') { return 'Apple Music' }
  if ($a -match 'vlc') { return 'VLC' }
  if ($a -match 'telegram') { return 'Telegram' }
  if ($a -match 'discord') { return 'Discord' }
  $n = ($aumid -split '[!\\]')[0] -replace '\.exe$', ''
  if ($n -match '^[^_]+_') { $n = ($n -split '_')[0] }
  if ($n -match '\.') { $n = ($n -split '\.')[-1] }
  return $n
}

function Set-Art($bmp) {
  if ($bmp) {
    $br = New-Object System.Windows.Media.ImageBrush $bmp
    $br.Stretch = [System.Windows.Media.Stretch]::UniformToFill
    $br.Freeze()
    $ui.ArtImg.Background = $br
    $ui.ArtImg.Visibility = 'Visible'
    $ui.ArtGlyph.Visibility = 'Hidden'
  } else {
    $ui.ArtImg.Visibility = 'Collapsed'
    $ui.ArtGlyph.Visibility = 'Visible'
  }
}

function Clear-MediaThumb {
  try { if ($M.thumbNet) { $M.thumbNet.Dispose() } } catch {}
  try { if ($M.thumbMs) { $M.thumbMs.Dispose() } } catch {}
  $M.thumbNet = $null; $M.thumbMs = $null; $M.thumbCopy = $null; $M.thumbOpen = $null
}

function Start-MediaThumb($props) {
  Clear-MediaThumb
  Set-Art $null
  try {
    if ($null -ne $props.Thumbnail) {
      $M.thumbOpen = ConvertTo-NetTask ($props.Thumbnail.OpenReadAsync()) ([Windows.Storage.Streams.IRandomAccessStreamWithContentType])
    }
  } catch { Write-Log $_ }
}

function Update-MediaThumb {
  try {
    if ($M.thumbOpen -and $M.thumbOpen.IsCompleted) {
      $t = $M.thumbOpen
      $M.thumbOpen = $null
      if ($t.Status -eq [System.Threading.Tasks.TaskStatus]::RanToCompletion -and $t.Result) {
        $M.thumbNet = [System.IO.WindowsRuntimeStreamExtensions]::AsStreamForRead($t.Result)
        $M.thumbMs = New-Object System.IO.MemoryStream
        $M.thumbCopy = $M.thumbNet.CopyToAsync($M.thumbMs)
      }
    }
    if ($M.thumbCopy -and $M.thumbCopy.IsCompleted) {
      $c = $M.thumbCopy
      $M.thumbCopy = $null
      if ($c.Status -eq [System.Threading.Tasks.TaskStatus]::RanToCompletion -and $M.thumbMs.Length -gt 0) {
        $M.thumbMs.Position = 0
        $bmp = New-Object System.Windows.Media.Imaging.BitmapImage
        $bmp.BeginInit()
        $bmp.CacheOption = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
        $bmp.DecodePixelWidth = 96
        $bmp.StreamSource = $M.thumbMs
        $bmp.EndInit()
        $bmp.Freeze()
        Set-Art $bmp
      }
      Clear-MediaThumb
    }
  } catch { Write-Log $_; Clear-MediaThumb }
}

function Set-MediaProps($p) {
  $title = [string]$p.Title
  $artist = [string]$p.Artist
  $app = ''
  try { $app = Get-AppName ([string]$M.session.SourceAppUserModelId) } catch {}
  if (-not $title) { $title = if ($app) { "Playing in $app" } else { 'Unknown track' } }
  $key = "$title|$artist|$app"
  if ($key -eq $M.key) { return }
  $M.key = $key; $M.title = $title; $M.artist = $artist; $M.app = $app
  $ui.MediaTitle.Text = $title
  $ui.MediaArtist.Text = if ($artist -and $app) { "$artist · $app" } elseif ($artist) { $artist } else { $app }
  $ui.MediaCard.ToolTip = if ($artist) { "$title — $artist" } else { $title }
  Start-MediaThumb $p
  if (-not $M.visible) { Set-MediaVisible $true }
  Update-Capsule
}

function Set-MediaVisible([bool]$on) {
  $M.visible = $on
  $ui.MediaCard.Visibility = Vis $on
  if ($on) { Sync-Volume }
  Update-Capsule
}

function Update-Media {
  if (-not $M.ok -or -not $D.mediaShow) { if ($M.visible) { Set-MediaVisible $false }; return }
  if ($M.mgrTask) {
    if (-not $M.mgrTask.IsCompleted) { return }
    if ($M.mgrTask.Status -eq [System.Threading.Tasks.TaskStatus]::RanToCompletion) { $M.mgr = $M.mgrTask.Result }
    else { $M.ok = $false; Write-Log 'Media session manager request failed' }
    $M.mgrTask = $null
    return
  }
  if (-not $M.mgr) { return }
  Update-MediaThumb
  if ($M.propsTask -and $M.propsTask.IsCompleted) {
    $pt = $M.propsTask
    $M.propsTask = $null
    if ($pt.Status -eq [System.Threading.Tasks.TaskStatus]::RanToCompletion -and $pt.Result) {
      try { Set-MediaProps $pt.Result } catch { Write-Log $_ }
    }
  }
  if (([datetime]::Now - $M.lastPoll).TotalMilliseconds -lt 900) { return }
  $M.lastPoll = [datetime]::Now

  $s = $null
  try { $s = $M.mgr.GetCurrentSession() } catch {}
  if ($null -eq $s) {
    $M.session = $null; $M.key = ''; $M.title = ''; $M.playing = $false
    if ($M.visible) { Set-MediaVisible $false }
    return
  }
  $M.session = $s
  try { $M.playing = ([string]$s.GetPlaybackInfo().PlaybackStatus -eq 'Playing') } catch { $M.playing = $false }
  if ($M.playing) { $ui.MediaPlayBtn.Content = [string][char]0xE769 } else { $ui.MediaPlayBtn.Content = [string][char]0xE768 }
  if (-not $M.propsTask) {
    try { $M.propsTask = ConvertTo-NetTask ($s.TryGetMediaPropertiesAsync()) ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties]) } catch {}
  }
  $frac = -1.0
  try {
    $tl = $s.GetTimelineProperties()
    $len = $tl.EndTime.TotalSeconds - $tl.StartTime.TotalSeconds
    if ($len -gt 1) {
      $pos = $tl.Position.TotalSeconds
      $age = ([DateTimeOffset]::Now - $tl.LastUpdatedTime).TotalSeconds
      if ($M.playing -and $age -gt 0 -and $age -lt 36000) { $pos += $age }
      $frac = [math]::Min(1.0, [math]::Max(0.0, $pos / $len))
    }
  } catch {}
  if ($frac -ge 0) { $ui.MediaProgress.Width = $ui.MediaTrack.ActualWidth * $frac } else { $ui.MediaProgress.Width = 0 }
  Update-Capsule
}

function Send-MediaCommand([string]$cmd) {
  if (-not $M.session) { return }
  try {
    switch ($cmd) {
      'toggle' { [void]$M.session.TryTogglePlayPauseAsync() }
      'next'   { [void]$M.session.TrySkipNextAsync() }
      'prev'   { [void]$M.session.TrySkipPreviousAsync() }
    }
  } catch { Write-Log $_ }
  $M.lastPoll = [datetime]::MinValue
}

function Sync-Volume {
  if (-not $script:NativeOk) { return }
  if ($ui.VolSlider.IsMouseCaptureWithin) { return }
  try {
    $v = [double][FocusWidgetNative.Audio]::GetVolume() * 100.0
    $mute = [FocusWidgetNative.Audio]::GetMute()
    $script:volSync = $true
    if ([math]::Abs($ui.VolSlider.Value - $v) -gt 0.5) { $ui.VolSlider.Value = $v }
    $script:volSync = $false
    if ($mute -or $v -lt 0.5) { $ui.VolBtn.Content = [string][char]0xE74F } else { $ui.VolBtn.Content = [string][char]0xE767 }
    $ui.VolSlider.ToolTip = "System volume: $([int][math]::Round($v))%"
  } catch { $script:volSync = $false }
}

# ─────────────────────────────── mini mode ───────────────────────────────

function Update-Capsule {
  if (-not $D.mini) { return }
  $ui.CapWx.Visibility = Vis ([bool]$D.wxShow -and $null -ne $W.data)
}

function Update-CardShape {
  # rounded card normally, a true pill in mini mode
  $h = $ui.Root.ActualHeight
  $r = 26.0
  if ($D.mini -and $h -gt 0) { $r = [math]::Floor($h / 2) }
  if ($r -ne $script:cardRadius) {
    $cr = New-Object System.Windows.CornerRadius $r
    $ui.Glass.CornerRadius = $cr; $ui.Sheen.CornerRadius = $cr; $ui.Rim.CornerRadius = $cr
    $script:cardRadius = $r
  }
  $rect = New-Object System.Windows.Rect 0, 0, $ui.Root.ActualWidth, $h
  $ui.Blobs.Clip = New-Object System.Windows.Media.RectangleGeometry $rect, $r, $r
}

function Set-Mini([bool]$on, [bool]$anchor = $true) {
  if ($on -and $ui.SettingsScroll.Visibility -eq [System.Windows.Visibility]::Visible) { Switch-Settings }
  $wa = [System.Windows.SystemParameters]::WorkArea
  $right = $window.Left + $window.ActualWidth
  $onRight = ($window.Left + $window.ActualWidth / 2) -gt ($wa.Left + $wa.Width / 2)
  $D.mini = $on
  $ui.HeaderRow.Visibility = Vis (-not $on)
  $ui.MainScroll.Visibility = Vis (-not $on)
  $ui.CapsulePanel.Visibility = Vis $on
  if ($on) {
    $ui.Body.Margin = Th 14 6 8 6
    $window.MinWidth = 0
    $window.MaxWidth = [double]::PositiveInfinity
    $window.ClearValue([System.Windows.FrameworkElement]::WidthProperty)
    $window.SizeToContent = [System.Windows.SizeToContent]::WidthAndHeight
  } else {
    $ui.Body.Margin = Th 22 16 22 20
    $window.SizeToContent = [System.Windows.SizeToContent]::Manual
    $window.MinWidth = 380
    $window.MaxWidth = 380
    $window.Width = 380
    $window.SizeToContent = [System.Windows.SizeToContent]::Height
  }
  $window.UpdateLayout()
  if ($anchor -and $onRight -and $window.ActualWidth -gt 0) { $window.Left = $right - $window.ActualWidth }
  Update-CardShape
  Update-Capsule
  Save-Data
}

# ─────────────────────────────── timer ───────────────────────────────

function Test-Day {
  $today = (Get-Date).ToString('yyyy-MM-dd')
  if ($D.statsDate -ne $today) {
    $D.statsDate = $today; $D.statsSessions = 0; $D.statsFocusSec = 0
    $S.cycle = 0
    Update-Stats; Update-Dots
  }
}

function Set-Mode([string]$mode) {
  $S.mode = $mode
  $S.running = $false
  $S.total = [double](Get-Minutes $mode) * 60
  $S.remaining = $S.total
  Apply-Theme
  Update-ModePills
  Update-All
  Update-Halo
}

function Start-Run {
  if ($S.remaining -le 0) { $S.remaining = $S.total }
  $S.endTime = [datetime]::Now.AddSeconds($S.remaining)
  $S.running = $true
  Update-TimerUI; Update-Halo; Save-Data
}

function Stop-Run {
  $S.remaining = [math]::Max(0.0, ($S.endTime - [datetime]::Now).TotalSeconds)
  $S.running = $false
  Update-TimerUI; Update-Halo; Save-Data
}

function Switch-Run { if ($S.running) { Stop-Run } else { Start-Run } }

function Reset-Run {
  $S.running = $false
  $S.total = [double](Get-Minutes $S.mode) * 60
  $S.remaining = $S.total
  Update-TimerUI; Update-Halo; Save-Data
}

function Skip-Mode {
  if ($S.mode -eq 'focus') { Set-Mode 'short' } else { Set-Mode 'focus' }
  Save-Data
}

function Step-SessionTime([int]$delta) {
  if ($S.running) { return }
  $mins = [int][math]::Round($S.remaining / 60.0)
  $mins = [math]::Min(240, [math]::Max(1, $mins + $delta))
  $S.total = [double]$mins * 60
  $S.remaining = $S.total
  Update-TimerUI
  Mark-Dirty
}

function Send-Alert([string]$title, [string]$msg) {
  if ($D.sound) {
    try {
      $played = $false
      foreach ($f in @('Alarm01.wav', 'Windows Notify Calendar.wav', 'notify.wav')) {
        $wav = Join-Path $env:WINDIR ('Media\' + $f)
        if (Test-Path -LiteralPath $wav) {
          $script:player = New-Object System.Media.SoundPlayer $wav
          $script:player.Play(); $played = $true; break
        }
      }
      if (-not $played) { [System.Media.SystemSounds]::Asterisk.Play() }
    } catch { Write-Log $_ }
  }
  try { if ($script:notify) { $script:notify.ShowBalloonTip(5000, $title, $msg, [System.Windows.Forms.ToolTipIcon]::None) } } catch {}
  if (-not $window.IsVisible) { $window.Show() }
  Start-Pulse
}

function Complete-Session {
  $S.running = $false
  if ($S.mode -eq 'focus') {
    Test-Day
    $D.statsSessions = [int]$D.statsSessions + 1
    $D.statsFocusSec = [double]$D.statsFocusSec + $S.total
    $S.cycle = [int]$S.cycle + 1
    $cur = Get-CurrentTask
    if ($cur) { $cur.pomos = [int]$cur.pomos + 1 }
    if ($S.cycle % 4 -eq 0) {
      $next = 'long'
      $msg = '4 sessions done! Time for a ' + (Get-Minutes 'long') + '-minute long break.'
    } else {
      $next = 'short'
      $msg = 'Take a ' + (Get-Minutes 'short') + '-minute break — stand up, stretch, drink some water.'
    }
    $title = 'Focus session complete'
  } else {
    $next = 'focus'
    $title = 'Break is over'
    $msg = 'Back to focus.'
  }
  Set-Mode $next
  if ($D.autoNext) { Start-Run }
  Render-Tasks
  Update-Stats; Update-Dots
  Send-Alert $title $msg
  Save-Data
}

function Switch-Settings {
  if ($ui.SettingsScroll.Visibility -eq [System.Windows.Visibility]::Visible) {
    Apply-Custom
    $ui.SettingsScroll.Visibility = [System.Windows.Visibility]::Collapsed
    $ui.MainScroll.Visibility = [System.Windows.Visibility]::Visible
    $ui.SettingsBtn.Tag = $null
  } else {
    $ui.ChkAutoNext.IsChecked = [bool]$D.autoNext
    $ui.ChkSound.IsChecked = [bool]$D.sound
    $ui.ChkAnim.IsChecked = [bool]$D.anim
    $ui.ChkStartup.IsChecked = (Test-Startup)
    $ui.ChkWeather.IsChecked = [bool]$D.wxShow
    $ui.ChkFahrenheit.IsChecked = [bool]$D.wxUnitF
    $ui.ChkCrypto.IsChecked = [bool]$D.cxShow
    $ui.ChkMedia.IsChecked = [bool]$D.mediaShow
    $ui.CoinsHint.Text = 'Showing: ' + ((Get-CoinList) -join ', ') + '. Up to 4 tickers, comma-separated. USD prices from Binance / CoinGecko.'
    Update-PresetPills
    Update-CityHint
    $ui.MainScroll.Visibility = [System.Windows.Visibility]::Collapsed
    $ui.SettingsScroll.Visibility = [System.Windows.Visibility]::Visible
    $ui.SettingsBtn.Tag = 'on'
  }
}

function Switch-Visible {
  if ($window.IsVisible) { $window.Hide() } else { $window.Show(); [void]$window.Activate() }
}

function Add-PlaceholderToggle($box, $placeholder) {
  $box.Tag = $placeholder
  $box.Add_TextChanged({ $this.Tag.Visibility = if ($this.Text.Length -gt 0) { 'Hidden' } else { 'Visible' } })
}

# ─────────────────────────────── startup ───────────────────────────────

try {
  $script:loadedCfgVer = 0
  Load-Data
  if ($script:loadedCfgVer -lt 3) {
    $D.wxUnitF = (-not $UseMetric)
    $D.cfgVer = 3
    if (Test-Path -LiteralPath $WxCache) { Remove-Item -LiteralPath $WxCache -Force -ErrorAction SilentlyContinue }
  }

  $window = [System.Windows.Markup.XamlReader]::Parse($Xaml)
  $ui = @{}
  foreach ($mt in [regex]::Matches($Xaml, 'x:Name="([A-Za-z0-9_]+)"')) {
    $n = $mt.Groups[1].Value
    $el = $window.FindName($n)
    if ($el) { $ui[$n] = $el }
  }

  Initialize-Native
  Initialize-Media

  $taskCheckStyle = $window.FindResource('TaskCheck')
  $iconBtnStyle   = $window.FindResource('IconBtn')
  $clearBrush     = B '#00FFFFFF'
  $hoverBrush     = B '#0FFFFFFF'
  $curRowBrush    = B '#1CFFFFFF'
  $dimBrush       = B '#33FFFFFF'
  $dimTextBrush   = B '#A6F2F4FF'
  $rainTextBrush  = B '#FF9EE6FF'
  $upBrush        = B '#FF5BE3A1'
  $downBrush      = B '#FFFF6B81'

  # liquid metal: chrome rim, accent and liquid that change hue with the mode
  $metal  = New-MetalBrush @('#FFFFFFFF', '#FF9AA4B8', '#FFEEF2FF', '#FF6F7892', '#FFF4F7FF', '#FFB3BDD3', '#FFFFFFFF')
  $accent = New-MetalBrush $ModeTheme.focus.accent
  $liquid = New-MetalBrush $ModeTheme.focus.liquid
  $ui.Rim.BorderBrush = $metal
  $ui.Arc.Stroke = $accent
  $ui.PlayBtn.Background = $accent
  $ui.MediaProgress.Background = $accent
  $ui.WaveFront.Data = New-WaveGeo 4.5 100 0
  $ui.WaveBack.Data = New-WaveGeo 6 130 1.3
  $ui.WaveFront.Fill = $liquid
  $ui.WaveBack.Fill = $liquid

  # weather icon materials
  $wxBr = @{
    sun   = New-VGrad @('#FFFFF6DA', '#FFFFCF5C', '#FFF2A13A')
    moon  = New-VGrad @('#FFF7F8FF', '#FFD3D9F0', '#FFA9B2D8')
    cloud = New-VGrad @('#FFFFFFFF', '#FFE6EAF5', '#FFAFB9D0')
    drop  = New-VGrad @('#FFB8F0FF', '#FF5DB4FF')
    snow  = New-VGrad @('#FFFFFFFF', '#FFCFE9FF')
    bolt  = New-VGrad @('#FFFFF3C4', '#FFFFC233', '#FFF08A1C')
    fog   = New-VGrad @('#E6FFFFFF', '#99C9D2E6')
  }
  $wxShadow = New-Object System.Windows.Media.Effects.DropShadowEffect
  $wxShadow.BlurRadius = 3; $wxShadow.ShadowDepth = 1; $wxShadow.Direction = 270; $wxShadow.Opacity = 0.35
  $wxShadow.Color = C '#FF000000'
  $wxShadow.Freeze()

  # ring geometry
  $arcFig = New-Object System.Windows.Media.PathFigure
  $arcFig.IsClosed = $false
  $arcFig.IsFilled = $false
  $arcSeg = New-Object System.Windows.Media.ArcSegment
  $arcSeg.SweepDirection = [System.Windows.Media.SweepDirection]::Clockwise
  $arcSeg.Size = New-Object System.Windows.Size 88, 88
  $arcFig.Segments.Add($arcSeg)
  $arcGeo = New-Object System.Windows.Media.PathGeometry
  $arcGeo.Figures.Add($arcFig)
  $ui.Arc.Data = $arcGeo

  # restore the timer
  $S.mode = 'focus'
  if ($ModeTheme.ContainsKey([string]$D.tMode)) { $S.mode = [string]$D.tMode }
  $S.total = [double](Get-Minutes $S.mode) * 60
  if ([double]$D.tTotal -ge 60) { $S.total = [double]$D.tTotal }
  $S.remaining = $S.total
  $S.cycle = [int]$D.tCycle
  try {
    if ($D.tRunning -and $D.tEnd) {
      if ($D.tEnd -is [datetime]) { $end = $D.tEnd }
      else { $end = [datetime]::Parse([string]$D.tEnd, $Inv, [System.Globalization.DateTimeStyles]::RoundtripKind) }
      $left = ($end - [datetime]::Now).TotalSeconds
      if ($left -gt 1 -and $left -le $S.total) { $S.endTime = $end; $S.remaining = $left; $S.running = $true }
    } elseif ([double]$D.tRemaining -gt 0 -and [double]$D.tRemaining -lt $S.total) {
      $S.remaining = [double]$D.tRemaining
    }
  } catch { Write-Log $_ }
  Test-Day

  # last known weather (shown instantly, refreshed right after start)
  if (Test-Path -LiteralPath $WxCache) {
    try {
      $W.data = [System.IO.File]::ReadAllText($WxCache, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
      $W.fetched = (Get-Item -LiteralPath $WxCache).LastWriteTime
    } catch { $W.data = $null }
  }

  # tray
  $bmp32 = New-AppBitmap 32
  $script:notify = New-Object System.Windows.Forms.NotifyIcon
  $script:notify.Icon = [System.Drawing.Icon]::FromHandle($bmp32.GetHicon())
  $script:notify.Text = 'Focus'
  $menu = New-Object System.Windows.Forms.ContextMenuStrip
  $miShow = $menu.Items.Add('Show / hide')
  $miShow.Add_Click({ Switch-Visible })
  $miRun = $menu.Items.Add('Start / pause')
  $miRun.Add_Click({ Switch-Run })
  $miMini = $menu.Items.Add('Mini mode on / off')
  $miMini.Add_Click({ if (-not $window.IsVisible) { $window.Show() }; Set-Mini (-not [bool]$D.mini) })
  $miNote = $menu.Items.Add('New sticky note')
  $miNote.Add_Click({ New-Note '' $null })
  $miNotes = $menu.Items.Add('Show sticky notes')
  $miNotes.Add_Click({ Show-AllStickies })
  [void]$menu.Items.Add('-')
  $miExit = $menu.Items.Add('Quit')
  $miExit.Add_Click({ $window.Close() })
  $script:notify.ContextMenuStrip = $menu
  $script:notify.Add_MouseClick({ if ($_.Button -eq [System.Windows.Forms.MouseButtons]::Left) { Switch-Visible } })
  $script:notify.Visible = $true

  # first paint
  if (-not $script:NativeOk) { $ui.VolBtn.Visibility = 'Collapsed'; $ui.VolSlider.Visibility = 'Collapsed' }
  $ui.ScratchBox.Text = [string]$D.noteText
  $ui.ScratchPlaceholder.Visibility = if ($ui.ScratchBox.Text.Length -gt 0) { 'Hidden' } else { 'Visible' }
  Apply-Theme
  Update-ModePills
  Update-PresetPills
  Apply-Topmost
  Set-Tab ([string]$D.tab)
  if (-not ($D.tab -in 'tasks', 'notes')) { Set-Tab 'tasks' }
  Apply-Collapsed
  Apply-WeatherVisible
  Apply-WxCompact
  Apply-CryptoVisible
  Update-WxTabs
  Update-NotesInfo
  Render-Tasks
  Render-Crypto
  Update-All
  Render-Weather
  $ui.ClockText.Text = Format-Clock ([datetime]::Now)
  $W.lastHour = [datetime]::Now.Hour

  # size limits and window position
  $wa = [System.Windows.SystemParameters]::WorkArea
  $maxBody = [math]::Max(320.0, $wa.Height - 40 - 36 - 28 - 24)
  $ui.MainScroll.MaxHeight = $maxBody
  $ui.SettingsScroll.MaxHeight = $maxBody
  $posL = $wa.Right - $window.Width - 16
  $posT = $wa.Top + 16
  if ($null -ne $D.left -and $null -ne $D.top) {
    $vl = [System.Windows.SystemParameters]::VirtualScreenLeft
    $vt = [System.Windows.SystemParameters]::VirtualScreenTop
    $vw = [System.Windows.SystemParameters]::VirtualScreenWidth
    $vh = [System.Windows.SystemParameters]::VirtualScreenHeight
    $l = [double]$D.left; $t = [double]$D.top
    if ($l -ge ($vl - 100) -and $l -le ($vl + $vw - 150) -and $t -ge ($vt - 20) -and $t -le ($vt + $vh - 80)) { $posL = $l; $posT = $t }
  }
  $window.Left = $posL
  $window.Top = $posT

  # ── window events ──
  $ui.Root.Add_SizeChanged({ Update-CardShape })

  $window.Add_MouseLeftButtonDown({
    if ($_.ClickCount -eq 2 -and $D.mini) { Set-Mini $false; return }
    if ($_.ButtonState -eq [System.Windows.Input.MouseButtonState]::Pressed) {
      try { $window.DragMove() } catch {}
      $D.left = $window.Left; $D.top = $window.Top
      Mark-Dirty
    }
  })

  $window.Add_KeyDown({
    if ($_.Key -eq [System.Windows.Input.Key]::Space -and -not ([System.Windows.Input.Keyboard]::FocusedElement -is [System.Windows.Controls.TextBox])) {
      Switch-Run; $_.Handled = $true
    }
  })

  $window.Add_StateChanged({ if ($window.WindowState -eq [System.Windows.WindowState]::Minimized) { $window.WindowState = [System.Windows.WindowState]::Normal } })

  $window.Add_IsVisibleChanged({ if ($window.IsVisible) { Set-Animations ([bool]$D.anim) } else { Set-Animations $false } })

  # ── timer events ──
  $ui.PlayBtn.Add_Click({ Switch-Run })
  $ui.CapPlayBtn.Add_Click({ Switch-Run })
  $ui.ResetBtn.Add_Click({ Reset-Run })
  $ui.SkipBtn.Add_Click({ Skip-Mode })
  $ui.ModeFocus.Add_Click({ Set-Mode 'focus'; Save-Data })
  $ui.ModeShort.Add_Click({ Set-Mode 'short'; Save-Data })
  $ui.ModeLong.Add_Click({ Set-Mode 'long'; Save-Data })
  $ui.RingBox.Add_MouseWheel({
    if ($S.running) { return }
    $step = 1
    if (([System.Windows.Input.Keyboard]::Modifiers -band [System.Windows.Input.ModifierKeys]::Shift) -ne 0) { $step = 5 }
    if ($_.Delta -lt 0) { $step = -$step }
    Step-SessionTime $step
    $_.Handled = $true
  })

  # ── header events ──
  $ui.MiniBtn.Add_Click({ Set-Mini $true })
  $ui.CapExpandBtn.Add_Click({ Set-Mini $false })
  $ui.PinBtn.Add_Click({ $D.topmost = -not [bool]$D.topmost; Apply-Topmost; Save-Data })
  $ui.SettingsBtn.Add_Click({ Switch-Settings })
  $ui.BackBtn.Add_Click({ Switch-Settings })
  $ui.HideBtn.Add_Click({ $window.Hide() })
  $ui.CloseBtn.Add_Click({ $window.Close() })
  $ui.ExitBtn.Add_Click({ $window.Close() })

  # ── tabs, tasks and notes ──
  $ui.TabTasks.Add_Click({ Open-Tab 'tasks' })
  $ui.TabNotes.Add_Click({ Open-Tab 'notes' })
  $ui.CollapseBtn.Add_Click({ $D.collapsed = -not [bool]$D.collapsed; Apply-Collapsed; Save-Data })
  $ui.ClearDoneBtn.Add_Click({ Clear-DoneTasks })

  $ui.AddBtn.Add_Click({ Add-Task })
  Add-PlaceholderToggle $ui.TaskInput $ui.Placeholder
  $ui.TaskInput.Add_KeyDown({
    if ($_.Key -eq [System.Windows.Input.Key]::Return) { Add-Task; $_.Handled = $true }
    elseif ($_.Key -eq [System.Windows.Input.Key]::Escape) { $ui.TaskInput.Text = ''; [void]$window.Focus(); $_.Handled = $true }
  })

  $ui.ScratchBox.Add_TextChanged({
    $D.noteText = $ui.ScratchBox.Text
    $ui.ScratchPlaceholder.Visibility = if ($ui.ScratchBox.Text.Length -gt 0) { 'Hidden' } else { 'Visible' }
    Mark-Dirty
  })
  $ui.PinScratchBtn.Add_Click({
    $txt = $ui.ScratchBox.Text
    if ($txt.Trim().Length -eq 0) { return }
    New-Note $txt $window
    $ui.ScratchBox.Text = ''
  })
  $ui.NewStickyBtn.Add_Click({ New-Note '' $window })
  $ui.ShowStickiesBtn.Add_Click({ Show-AllStickies })

  # ── media ──
  $ui.MediaPlayBtn.Add_Click({ Send-MediaCommand 'toggle' })
  $ui.MediaNextBtn.Add_Click({ Send-MediaCommand 'next' })
  $ui.MediaPrevBtn.Add_Click({ Send-MediaCommand 'prev' })
  $ui.VolSlider.Add_ValueChanged({
    if ($script:volSync -or -not $script:NativeOk) { return }
    try {
      [FocusWidgetNative.Audio]::SetVolume([single]($ui.VolSlider.Value / 100.0))
      if ([FocusWidgetNative.Audio]::GetMute() -and $ui.VolSlider.Value -gt 0) { [FocusWidgetNative.Audio]::SetMute($false) }
      $ui.VolBtn.Content = if ($ui.VolSlider.Value -lt 0.5) { [string][char]0xE74F } else { [string][char]0xE767 }
      $ui.VolSlider.ToolTip = "System volume: $([int][math]::Round($ui.VolSlider.Value))%"
    } catch { Write-Log $_ }
  })
  $ui.VolSlider.Add_MouseWheel({ $ui.VolSlider.Value = [math]::Min(100, [math]::Max(0, $ui.VolSlider.Value + [math]::Sign($_.Delta) * 4)); $_.Handled = $true })
  $ui.VolBtn.Add_Click({
    if (-not $script:NativeOk) { return }
    try { [FocusWidgetNative.Audio]::SetMute(-not [FocusWidgetNative.Audio]::GetMute()) } catch { Write-Log $_ }
    Sync-Volume
  })

  # ── weather events ──
  $ui.WxHourlyTab.Add_Click({ $D.wxView = 'hourly'; Update-WxTabs; Render-Weather; Save-Data })
  $ui.WxDailyTab.Add_Click({ $D.wxView = 'daily'; Update-WxTabs; Render-Weather; Save-Data })
  $ui.WxCollapseBtn.Add_Click({ $D.wxCompact = -not [bool]$D.wxCompact; Apply-WxCompact; Save-Data })
  $ui.ChkWeather.Add_Click({
    $D.wxShow = [bool]$this.IsChecked
    Apply-WeatherVisible
    if ($D.wxShow) { $W.next = [datetime]::Now } else { Stop-Fetch 'wx' }
    Save-Data
  })
  $ui.ChkFahrenheit.Add_Click({
    $D.wxUnitF = [bool]$this.IsChecked
    Stop-Fetch 'wx'
    $W.next = [datetime]::Now
    Save-Data
  })
  $ui.CitySetBtn.Add_Click({ Find-City })
  Add-PlaceholderToggle $ui.CityInput $ui.CityPlaceholder
  $ui.CityInput.Add_KeyDown({
    if ($_.Key -eq [System.Windows.Input.Key]::Return) { Find-City; $_.Handled = $true }
    elseif ($_.Key -eq [System.Windows.Input.Key]::Escape) { $ui.CityInput.Text = ''; [void]$window.Focus(); $_.Handled = $true }
  })
  $ui.LocateBtn.Add_Click({
    $D.wxAuto = $true
    $W.locChecked = $false
    $ui.CityHint.Text = 'Detecting your location…'
    Save-Data
    Start-Fetch 'wx' 'https://ipapi.co/json/' 'ip1'
  })

  # ── crypto & media settings ──
  $ui.ChkCrypto.Add_Click({
    $D.cxShow = [bool]$this.IsChecked
    Apply-CryptoVisible
    if ($D.cxShow) { $X.next = [datetime]::Now } else { Stop-Fetch 'cx' }
    Save-Data
  })
  Add-PlaceholderToggle $ui.CoinsInput $ui.CoinsPlaceholder
  $ui.CoinsSetBtn.Add_Click({ Apply-Coins })
  $ui.CoinsInput.Add_KeyDown({
    if ($_.Key -eq [System.Windows.Input.Key]::Return) { Apply-Coins; $_.Handled = $true }
    elseif ($_.Key -eq [System.Windows.Input.Key]::Escape) { $ui.CoinsInput.Text = ''; [void]$window.Focus(); $_.Handled = $true }
  })
  $ui.ChkMedia.Add_Click({ $D.mediaShow = [bool]$this.IsChecked; if (-not $D.mediaShow) { Set-MediaVisible $false }; $M.lastPoll = [datetime]::MinValue; Save-Data })

  # ── durations ──
  foreach ($i in 1..4) {
    $ui["Preset$i"].Add_Click({
      $D.preset = [int]$this.Name.Substring(6)
      Update-PresetPills
      if (-not $S.running) { Set-Mode $S.mode }
      Save-Data
    })
  }
  $ui.PresetC.Add_Click({
    $D.preset = 0
    Update-PresetPills
    if (-not $S.running) { Set-Mode $S.mode }
    Save-Data
  })
  foreach ($bx in @($ui.CusFocus, $ui.CusShort, $ui.CusLong)) {
    $bx.Add_PreviewTextInput({ if ($_.Text -notmatch '^[0-9]+$') { $_.Handled = $true } })
    $bx.Add_KeyDown({ if ($_.Key -eq [System.Windows.Input.Key]::Return) { Apply-Custom; [void]$window.Focus(); $_.Handled = $true } })
    $bx.Add_LostKeyboardFocus({ Apply-Custom })
  }

  # ── general settings ──
  $ui.ChkAutoNext.Add_Click({ $D.autoNext = [bool]$this.IsChecked; Save-Data })
  $ui.ChkSound.Add_Click({ $D.sound = [bool]$this.IsChecked; Save-Data })
  $ui.ChkAnim.Add_Click({ $D.anim = [bool]$this.IsChecked; Set-Animations ([bool]$D.anim); Save-Data })
  $ui.ChkStartup.Add_Click({ Set-Startup ([bool]$this.IsChecked); $this.IsChecked = (Test-Startup) })

  $window.Add_Closing({
    $script:quitting = $true
    Save-Data
    try { $timer.Stop() } catch {}
    try { Stop-Fetch 'wx'; Stop-Fetch 'cx' } catch {}
    try { $script:notify.Visible = $false; $script:notify.Dispose() } catch {}
  })
  $window.Add_Closed({ [System.Windows.Threading.Dispatcher]::CurrentDispatcher.InvokeShutdown() })

  $window.Dispatcher.Add_UnhandledException({ Write-Log $_.Exception; $_.Handled = $true })

  # main tick
  $timer = New-Object System.Windows.Threading.DispatcherTimer
  $timer.Interval = [TimeSpan]::FromMilliseconds(250)
  $timer.Add_Tick({
    try {
      if ($S.running) {
        $S.remaining = ($S.endTime - [datetime]::Now).TotalSeconds
        if ($S.remaining -le 0) { $S.remaining = 0; Complete-Session } else { Update-TimerUI }
      }
      $now = [datetime]::Now
      $clock = Format-Clock $now
      if ($ui.ClockText.Text -ne $clock) {
        $ui.ClockText.Text = $clock
        Test-Day
        if ($now.Hour -ne $W.lastHour) { $W.lastHour = $now.Hour; Render-Weather }
      }
      Update-WeatherNet
      Update-CryptoNet
      Update-Media
      if (($now - $script:volTick).TotalSeconds -ge 2) { $script:volTick = $now; if ($M.visible) { Sync-Volume } }
      if ($script:dirtyAt -and ($now - $script:dirtyAt).TotalSeconds -ge 1.2) { $script:dirtyAt = $null; Save-Data }
      if ($showEvt.WaitOne(0)) { $window.Show(); [void]$window.Activate() }
      if ($quitEvt.WaitOne(0)) { $window.Close() }
    } catch { Write-Log $_ }
  })
  $timer.Start()

  $window.Show()
  if ($D.mini) { Set-Mini $true $false }
  Set-Animations ([bool]$D.anim)
  foreach ($n in @($D.notes)) { try { Show-Sticky $n } catch { Write-Log $_ } }
  [System.Windows.Threading.Dispatcher]::Run()
} catch {
  Show-Fatal ($_ | Out-String)
} finally {
  try { if ($script:notify) { $script:notify.Visible = $false; $script:notify.Dispose() } } catch {}
  try { $script:Mutex.ReleaseMutex(); $script:Mutex.Dispose() } catch {}
}
