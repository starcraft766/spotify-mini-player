#requires -Version 5.1
<#
  Spotify Mini Player - Rebuilt Modern Windows Desktop Widget
  - Rich blurred album-art glass backdrop + automatic dominant color extraction
  - Clean minimalist layout with hover-reveal controls & Spotify-only volume mixer
  - Live 2-line synced lyrics (LRCLIB), real seekable progress bar, 5 smooth animations
  - Pure floating-text Transparent HUD mode + Opacity slider + System Tray
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:AppVersion = '1.2.0'
$script:UpdateRepo = 'starcraft766/spotify-mini-player'

# Yield CPU priority to games so the widget never competes with gameplay
try {
    [System.Diagnostics.Process]::GetCurrentProcess().PriorityClass = [System.Diagnostics.ProcessPriorityClass]::BelowNormal
} catch {}

# Automatically replace any older running instance so relaunching always applies updates
try {
    $others = Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -like '*SpotifyMiniPlayer.ps1*' }
    foreach ($p in $others) {
        Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue
    }
    if ($others) { Start-Sleep -Milliseconds 250 }
} catch {}

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Runtime.WindowsRuntime
Add-Type -AssemblyName System.Net.Http
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# Win32 overlay, media keys, and Windows Core Audio Spotify-only mixer
Add-Type @"
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;

public static class Win32Overlay {
    public const int SW_SHOWNOACTIVATE = 4;
    public static readonly IntPtr HWND_TOPMOST = new IntPtr(-1);
    public const uint SWP_NOMOVE = 0x0002;
    public const uint SWP_NOSIZE = 0x0001;
    public const uint SWP_NOACTIVATE = 0x0010;
    public const uint SWP_SHOWWINDOW = 0x0040;

    [DllImport("user32.dll")]
    public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint uFlags);

    [DllImport("user32.dll", SetLastError = true)]
    public static extern int GetWindowLong(IntPtr hWnd, int nIndex);

    [DllImport("user32.dll", SetLastError = true)]
    public static extern int SetWindowLong(IntPtr hWnd, int nIndex, int dwNewLong);

    public const int GWL_EXSTYLE = -20;
    public const int WS_EX_TRANSPARENT = 0x00000020;
    public const int WS_EX_TOOLWINDOW  = 0x00000080;
    public const int WS_EX_NOACTIVATE  = 0x08000000;

    public static void ApplyGamingWindowStyle(IntPtr hWnd, bool clickThrough, bool allowFocus) {
        if (hWnd == IntPtr.Zero) return;
        int ex = GetWindowLong(hWnd, GWL_EXSTYLE);
        ex |= WS_EX_TOOLWINDOW;
        if (allowFocus) ex &= ~WS_EX_NOACTIVATE;
        else ex |= WS_EX_NOACTIVATE;
        if (clickThrough) ex |= WS_EX_TRANSPARENT;
        else ex &= ~WS_EX_TRANSPARENT;
        SetWindowLong(hWnd, GWL_EXSTYLE, ex);
    }

    [DllImport("user32.dll")] private static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);
    [DllImport("user32.dll")] private static extern IntPtr MonitorFromWindow(IntPtr hwnd, uint dwFlags);
    [DllImport("user32.dll", CharSet = CharSet.Auto)] private static extern bool GetMonitorInfo(IntPtr hMonitor, ref MONITORINFO lpmi);
    [DllImport("user32.dll")] private static extern bool GetClipCursor(out RECT lpRect);

    // True only when a 3D game locks the mouse into a tiny camera-capture region (works even with custom in-game cursors!)
    public static bool IsCameraLocked() {
        try {
            RECT clip;
            if (GetClipCursor(out clip)) {
                int w = clip.Right - clip.Left;
                int h = clip.Bottom - clip.Top;
                return (w > 0 && h > 0 && (w < 200 || h < 200));
            }
            return false;
        } catch { return false; }
    }

    [StructLayout(LayoutKind.Sequential)] private struct RECT { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Auto)]
    private struct MONITORINFO {
        public int cbSize;
        public RECT rcMonitor;
        public RECT rcWork;
        public uint dwFlags;
    }

    public static bool IsFullscreenAppFocused(IntPtr selfHwnd) {
        try {
            IntPtr fg = GetForegroundWindow();
            if (fg == IntPtr.Zero || fg == selfHwnd) return false;
            uint pid;
            GetWindowThreadProcessId(fg, out pid);
            if (pid == 0) return false;
            string pname = "";
            try { pname = Process.GetProcessById((int)pid).ProcessName.ToLowerInvariant(); } catch {}
            if (pname == "explorer" || pname == "shellexperiencehost" || pname == "searchhost" || pname == "startmenuexperiencehost") return false;
            if (pname == "xboxpcapp" || pname == "xboxapp" || pname == "gamebar" || pname == "sotgame") return true;

            RECT r;
            if (!GetWindowRect(fg, out r)) return false;
            IntPtr mon = MonitorFromWindow(fg, 2);
            MONITORINFO mi = new MONITORINFO();
            mi.cbSize = Marshal.SizeOf(typeof(MONITORINFO));
            if (!GetMonitorInfo(mon, ref mi)) return false;

            int monW = mi.rcMonitor.Right - mi.rcMonitor.Left;
            int monH = mi.rcMonitor.Bottom - mi.rcMonitor.Top;
            int winW = r.Right - r.Left;
            int winH = r.Bottom - r.Top;
            return (winW >= monW - 4 && winH >= monH - 4);
        } catch { return false; }
    }

    [DllImport("user32.dll")]
    public static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, UIntPtr dwExtraInfo);

    public const byte VK_MEDIA_NEXT_TRACK = 0xB0;
    public const byte VK_MEDIA_PREV_TRACK = 0xB1;
    public const byte VK_MEDIA_PLAY_PAUSE = 0xB3;
    public const uint KEYEVENTF_KEYUP = 0x0002;

    public static void SendMediaKey(byte vk) {
        keybd_event(vk, 0, 0, UIntPtr.Zero);
        keybd_event(vk, 0, KEYEVENTF_KEYUP, UIntPtr.Zero);
    }
}

public static class SpotifyAudioMixer {
    [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")]
    private class MMDeviceEnumeratorComObject {}

    private enum EDataFlow { eRender = 0, eCapture = 1, eAll = 2 }
    private enum ERole { eConsole = 0, eMultimedia = 1, eCommunications = 2 }

    [Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMMDeviceEnumerator {
        [PreserveSig] int EnumAudioEndpoints(EDataFlow dataFlow, uint dwStateMask, out IMMDeviceCollection ppDevices);
        [PreserveSig] int GetDefaultAudioEndpoint(EDataFlow dataFlow, ERole role, out IMMDevice ppDevice);
    }

    [Guid("0BD7A1BE-7A1A-44DB-8397-CC5392387B5E"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMMDeviceCollection {
        [PreserveSig] int GetCount(out uint pcDevices);
        [PreserveSig] int Item(uint nDevice, out IMMDevice ppDevice);
    }

    [Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMMDevice {
        [PreserveSig] int Activate(ref Guid iid, int dwClsCtx, IntPtr pActivationParams, [MarshalAs(UnmanagedType.IUnknown)] out object ppInterface);
    }

    [Guid("77AA99A0-1BD6-484F-8BC7-2C654C9A9B6F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IAudioSessionManager2 {
        int NotImpl1();
        int NotImpl2();
        [PreserveSig] int GetSessionEnumerator(out IAudioSessionEnumerator SessionEnum);
    }

    [Guid("E2F5BB11-0570-40CA-ACDD-3AA01277DEE8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IAudioSessionEnumerator {
        [PreserveSig] int GetCount(out int SessionCount);
        [PreserveSig] int GetSession(int SessionCount, out IAudioSessionControl2 Session);
    }

    [Guid("bfb7ff88-7239-4fc9-8fa2-07c950be9c6d"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IAudioSessionControl2 {
        [PreserveSig] int GetState(out int pRetVal);
        int NotImpl1(); int NotImpl2(); int NotImpl3(); int NotImpl4();
        int NotImpl5(); int NotImpl6(); int NotImpl7(); int NotImpl8();
        [PreserveSig] int GetSessionIdentifier([MarshalAs(UnmanagedType.LPWStr)] out string pRetVal);
        [PreserveSig] int GetSessionInstanceIdentifier([MarshalAs(UnmanagedType.LPWStr)] out string pRetVal);
        [PreserveSig] int GetProcessId(out uint pRetVal);
    }

    [Guid("87CE5498-68D6-44E5-9215-6DA47EF883D8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface ISimpleAudioVolume {
        [PreserveSig] int SetMasterVolume(float fLevel, ref Guid EventContext);
        [PreserveSig] int GetMasterVolume(out float pfLevel);
        [PreserveSig] int SetMute(bool bMute, ref Guid EventContext);
        [PreserveSig] int GetMute(out bool pbMute);
    }

    [Guid("C02216F6-8C67-4B5B-9D00-D008E73E0064"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IAudioMeterInformation {
        [PreserveSig] int GetPeakValue(out float pfPeak);
    }

    private class SpotifySessionEntry {
        public ISimpleAudioVolume Volume;
        public IAudioMeterInformation Meter;
        public int State; // 1 = Active, 0 = Inactive
    }

    private static List<SpotifySessionEntry> FindAllSpotifySessions() {
        var list = new List<SpotifySessionEntry>();
        var enumerator = (IMMDeviceEnumerator)(new MMDeviceEnumeratorComObject());
        IMMDeviceCollection col;
        enumerator.EnumAudioEndpoints(EDataFlow.eRender, 1, out col); // DEVICE_STATE_ACTIVE = 1
        if (col == null) return list;

        uint devCount;
        col.GetCount(out devCount);
        Guid iid = typeof(IAudioSessionManager2).GUID;

        for (uint d = 0; d < devCount; d++) {
            try {
                IMMDevice device;
                col.Item(d, out device);
                if (device == null) continue;
                object o;
                device.Activate(ref iid, 23, IntPtr.Zero, out o);
                var mgr = o as IAudioSessionManager2;
                if (mgr == null) continue;

                IAudioSessionEnumerator sessionEnum;
                mgr.GetSessionEnumerator(out sessionEnum);
                int count;
                sessionEnum.GetCount(out count);

                for (int i = 0; i < count; i++) {
                    IAudioSessionControl2 ctl;
                    sessionEnum.GetSession(i, out ctl);
                    if (ctl == null) continue;
                    uint pid;
                    ctl.GetProcessId(out pid);
                    if (pid == 0) continue;
                    try {
                        var proc = Process.GetProcessById((int)pid);
                        if (proc.ProcessName.Equals("Spotify", StringComparison.OrdinalIgnoreCase)) {
                            int state = 0;
                            ctl.GetState(out state);
                            var vol = ctl as ISimpleAudioVolume;
                            var meter = ctl as IAudioMeterInformation;
                            if (vol != null) {
                                list.Add(new SpotifySessionEntry { Volume = vol, Meter = meter, State = state });
                            }
                        }
                    } catch {}
                }
            } catch {}
        }

        // Put actively playing sessions (State == 1) first
        list.Sort((a, b) => b.State.CompareTo(a.State));
        return list;
    }

    private static List<IAudioMeterInformation> cachedMeters = new List<IAudioMeterInformation>();
    private static DateTime lastMeterRefresh = DateTime.MinValue;

    public static void InvalidateMeterCache() {
        cachedMeters.Clear();
    }

    public static float GetSpotifyPeak() {
        try {
            // Only scan audio endpoints once per 45s (or when invalidated on track change) to avoid periodic hiccups
            if (cachedMeters.Count == 0 || (DateTime.UtcNow - lastMeterRefresh).TotalSeconds > 45.0) {
                cachedMeters.Clear();
                lastMeterRefresh = DateTime.UtcNow;
                foreach (var entry in FindAllSpotifySessions()) {
                    if (entry.Meter != null) cachedMeters.Add(entry.Meter);
                }
            }
            float maxPeak = 0f;
            foreach (var m in cachedMeters) {
                float p = 0f;
                m.GetPeakValue(out p);
                if (p > maxPeak) maxPeak = p;
            }
            return maxPeak;
        } catch {
            cachedMeters.Clear();
            return 0f;
        }
    }

    public static float GetVolume() {
        try {
            var sessions = FindAllSpotifySessions();
            if (sessions.Count == 0) return -1f;
            float level;
            sessions[0].Volume.GetMasterVolume(out level);
            return level;
        } catch { return -1f; }
    }

    public static bool GetMute() {
        try {
            var sessions = FindAllSpotifySessions();
            if (sessions.Count == 0) return false;
            bool muted;
            sessions[0].Volume.GetMute(out muted);
            return muted;
        } catch { return false; }
    }

    public static bool SetVolume(float level) {
        try {
            var sessions = FindAllSpotifySessions();
            if (sessions.Count == 0) return false;
            if (level < 0f) level = 0f;
            if (level > 1f) level = 1f;
            Guid g = Guid.Empty;
            foreach (var s in sessions) {
                s.Volume.SetMasterVolume(level, ref g);
                if (level > 0f) s.Volume.SetMute(false, ref g);
            }
            return true;
        } catch { return false; }
    }

    public static bool ToggleMute() {
        try {
            var sessions = FindAllSpotifySessions();
            if (sessions.Count == 0) return false;
            bool muted;
            sessions[0].Volume.GetMute(out muted);
            bool next = !muted;
            Guid g = Guid.Empty;
            foreach (var s in sessions) {
                s.Volume.SetMute(next, ref g);
            }
            return next;
        } catch { return false; }
    }
}
"@

# Settings persistence (StrictMode-safe property reads + saves exact dragged position too)
$script:SettingsPath = Join-Path $PSScriptRoot 'settings.json'
$script:Settings = [pscustomobject]@{
    AnimationStyle   = 'DropDown'     # DropDown | SlideUp | SlideRight | PopBounce | SmoothFade | ZoomPop
    AccentColor      = 'Auto'         # 'Auto' (album art) or '#RRGGBB'
    TextColor        = '#FFFFFF'      # 'Auto' (match accent) or '#RRGGBB'
    CardTheme        = 'AlbumBlur'    # AlbumBlur | Glass | Dark | Transparent | PitchBlack
    CornerPosition   = 'TopCenter'    # TopCenter | BottomRight | BottomLeft | TopRight | TopLeft
    AutoPopupEnabled = $true
    IsPinned         = $false
    ShowLyrics       = $true
    SubtitleMode     = $false         # Separate movie-subtitle floating lyrics window
    SubtitleLeft     = -1.0
    SubtitleTop      = -1.0
    GameModeLowGpu   = $true          # True = ultra-lightweight rendering
    SmoothInGameFx   = $true          # True = full 60fps lyrics/FX even while a fullscreen game is focused
    ResourcePriority = 'Normal'       # Eco | Normal | High (process CPU/UI priority)
    ClickThrough     = $false         # Manual click-through override
    AutoClickThrough = $false         # Keep island interactive for in-game cursors by default (no focus steal via WS_EX_NOACTIVATE)
    DynamicIsland    = $false         # Collapses to sleek Micro Pill instead of hiding completely
    AutoHideSeconds  = 6              # 3 .. 15 seconds
    CardOpacity      = 1.0            # 0.15 .. 1.0
    TransparentTint  = 0.85           # 0.0 .. 1.0 (background tint across ALL card styles)
    WidgetSize       = 'Medium'       # Compact | Medium | Wide
    SubtitleSize     = 'Medium'       # Small | Medium | Large | Cinema
    FontFamily       = 'Segoe UI'     # Segoe UI | Bahnschrift | Trebuchet MS | Georgia | Consolas | Impact
    LyricVisualMode  = 'WordFX'       # WordFX | Spotlight | Classic
    LyricSyncOffset  = 0.0            # -3.0 .. +3.0 seconds fine-tune offset
    AutoSyncListener = $true          # Intelligent real-time vocal-onset & audio-envelope auto-sync
    ScreenWordFx     = $true          # Fullscreen click-through edge FX on power words
    DrumHitFx        = $true          # Bigger shockwave + thump effect on drum/bass hits
    ContextMoodFx    = $true          # Smart song-level mood/vibe & context-aware FX adaptation
    BassFxScale      = 0.55           # 0.0 .. 1.0 bass beat bounce & spark scale
    FxIntensity      = 'Medium'       # Low | Medium | High | Max
    HasCustomPos     = $false
    CustomLeft       = -1.0
    CustomTop        = -1.0
}

function Get-JsonProp($Obj, [string]$Name) {
    if ($null -eq $Obj) { return $null }
    $prop = $Obj.PSObject.Properties[$Name]
    if ($null -eq $prop) { return $null }
    return $prop.Value
}

function Load-Settings {
    if (-not (Test-Path $script:SettingsPath)) { return }
    try {
        $loaded = Get-Content $script:SettingsPath -Raw | ConvertFrom-Json

        $v = Get-JsonProp $loaded 'AnimationStyle'
        if ($v -in @('DropDown', 'SlideUp', 'SlideRight', 'PopBounce', 'SmoothFade', 'ZoomPop')) { $script:Settings.AnimationStyle = $v }

        $v = Get-JsonProp $loaded 'AccentColor'
        if ($v -eq 'Auto' -or $v -match '^#[0-9A-Fa-f]{6}$') { $script:Settings.AccentColor = $v }

        $v = Get-JsonProp $loaded 'TextColor'
        if ($v -eq 'Auto' -or $v -match '^#[0-9A-Fa-f]{6}$') { $script:Settings.TextColor = $v }

        $v = Get-JsonProp $loaded 'CardTheme'
        if ($v -in @('AlbumBlur', 'Glass', 'Dark', 'Transparent', 'PitchBlack')) { $script:Settings.CardTheme = $v }

        $v = Get-JsonProp $loaded 'CornerPosition'
        if ($v -in @('TopCenter', 'BottomRight', 'BottomLeft', 'TopRight', 'TopLeft')) { $script:Settings.CornerPosition = $v }

        $v = Get-JsonProp $loaded 'AutoPopupEnabled'
        if ($null -ne $v) { $script:Settings.AutoPopupEnabled = [bool]$v }

        $v = Get-JsonProp $loaded 'IsPinned'
        if ($null -ne $v) { $script:Settings.IsPinned = [bool]$v }

        $v = Get-JsonProp $loaded 'ShowLyrics'
        if ($null -ne $v) { $script:Settings.ShowLyrics = [bool]$v }

        $v = Get-JsonProp $loaded 'SubtitleMode'
        if ($null -ne $v) { $script:Settings.SubtitleMode = [bool]$v }

        $v = Get-JsonProp $loaded 'SubtitleLeft'
        if ($null -ne $v) { $script:Settings.SubtitleLeft = [double]$v }

        $v = Get-JsonProp $loaded 'SubtitleTop'
        if ($null -ne $v) { $script:Settings.SubtitleTop = [double]$v }

        $v = Get-JsonProp $loaded 'GameModeLowGpu'
        if ($null -ne $v) { $script:Settings.GameModeLowGpu = [bool]$v }

        $v = Get-JsonProp $loaded 'SmoothInGameFx'
        if ($null -ne $v) { $script:Settings.SmoothInGameFx = [bool]$v }

        $v = Get-JsonProp $loaded 'ResourcePriority'
        if ($v -in @('Eco', 'Normal', 'High')) { $script:Settings.ResourcePriority = $v }

        $v = Get-JsonProp $loaded 'ClickThrough'
        if ($null -ne $v) { $script:Settings.ClickThrough = [bool]$v }

        $v = Get-JsonProp $loaded 'AutoClickThrough'
        if ($null -ne $v) { $script:Settings.AutoClickThrough = [bool]$v }

        $v = Get-JsonProp $loaded 'DynamicIsland'
        if ($null -ne $v) { $script:Settings.DynamicIsland = [bool]$v }

        $v = Get-JsonProp $loaded 'AutoHideSeconds'
        if ($null -ne $v) { $script:Settings.AutoHideSeconds = [Math]::Min(300, [Math]::Max(1, [int]$v)) }

        $v = Get-JsonProp $loaded 'CardOpacity'
        if ($null -ne $v) { $script:Settings.CardOpacity = [Math]::Min(1.0, [Math]::Max(0.15, [double]$v)) }

        $v = Get-JsonProp $loaded 'TransparentTint'
        if ($null -ne $v) { $script:Settings.TransparentTint = [Math]::Min(1.0, [Math]::Max(0.0, [double]$v)) }

        $v = Get-JsonProp $loaded 'WidgetSize'
        if ($v -in @('Compact', 'Medium', 'Wide')) { $script:Settings.WidgetSize = $v }

        $v = Get-JsonProp $loaded 'SubtitleSize'
        if ($v -in @('Small', 'Medium', 'Large', 'Cinema')) { $script:Settings.SubtitleSize = $v }

        $v = Get-JsonProp $loaded 'FontFamily'
        if (-not [string]::IsNullOrWhiteSpace([string]$v)) { $script:Settings.FontFamily = [string]$v }

        $v = Get-JsonProp $loaded 'LyricVisualMode'
        if ($v -in @('WordFX', 'Spotlight', 'Classic')) { $script:Settings.LyricVisualMode = $v }

        $v = Get-JsonProp $loaded 'LyricSyncOffset'
        if ($null -ne $v) { $script:Settings.LyricSyncOffset = [Math]::Round([Math]::Min(3.0, [Math]::Max(-3.0, [double]$v)), 2) }

        $v = Get-JsonProp $loaded 'AutoSyncListener'
        if ($null -ne $v) { $script:Settings.AutoSyncListener = [bool]$v }

        $v = Get-JsonProp $loaded 'ScreenWordFx'
        if ($null -ne $v) { $script:Settings.ScreenWordFx = [bool]$v }

        $v = Get-JsonProp $loaded 'DrumHitFx'
        if ($null -ne $v) { $script:Settings.DrumHitFx = [bool]$v }

        $v = Get-JsonProp $loaded 'ContextMoodFx'
        if ($null -ne $v) { $script:Settings.ContextMoodFx = [bool]$v }

        $v = Get-JsonProp $loaded 'BassFxScale'
        if ($null -ne $v) { $script:Settings.BassFxScale = [Math]::Min(1.0, [Math]::Max(0.0, [double]$v)) }

        $v = Get-JsonProp $loaded 'FxIntensity'
        if ($v -in @('Low', 'Medium', 'High', 'Max')) { $script:Settings.FxIntensity = $v }

        $v = Get-JsonProp $loaded 'HasCustomPos'
        if ($null -ne $v) { $script:Settings.HasCustomPos = [bool]$v }

        $v = Get-JsonProp $loaded 'CustomLeft'
        if ($null -ne $v) { $script:Settings.CustomLeft = [double]$v }

        $v = Get-JsonProp $loaded 'CustomTop'
        if ($null -ne $v) { $script:Settings.CustomTop = [double]$v }
    } catch {}
}

function Save-Settings {
    try {
        $json = $script:Settings | ConvertTo-Json -Depth 3
        [System.IO.File]::WriteAllText($script:SettingsPath, $json, [System.Text.Encoding]::UTF8)
    } catch {}
}

Load-Settings

# Load one-time Spotify PKCE OAuth & In-App Volume API helper
$oauthScript = Join-Path $PSScriptRoot 'SpotifyOAuth.ps1'
if (Test-Path $oauthScript) { . $oauthScript }

# Color helpers
$script:ActiveAccentHex = '#1DB954'
$script:AlbumAccentHex  = '#1DB954'

function Convert-HexToColor([string]$Hex, [byte]$Alpha = 255) {
    $clean = $Hex.TrimStart('#')
    $r = [Convert]::ToByte($clean.Substring(0, 2), 16)
    $g = [Convert]::ToByte($clean.Substring(2, 2), 16)
    $b = [Convert]::ToByte($clean.Substring(4, 2), 16)
    return [System.Windows.Media.Color]::FromArgb($Alpha, $r, $g, $b)
}

function New-HexBrush([string]$Hex, [byte]$Alpha = 255) {
    return (New-Object System.Windows.Media.SolidColorBrush((Convert-HexToColor $Hex $Alpha)))
}

# Extract a vibrant readable accent color from album art bytes
function Get-VibrantAccentFromBytes([byte[]]$Bytes) {
    if ($null -eq $Bytes -or $Bytes.Length -eq 0) { return '#1DB954' }
    try {
        $ms = New-Object System.IO.MemoryStream(, $Bytes)
        $src = [System.Drawing.Image]::FromStream($ms)
        $small = New-Object System.Drawing.Bitmap($src, 16, 16)
        $bestScore = -1.0
        $bestR = 29; $bestG = 185; $bestB = 84

        for ($y = 2; $y -lt 14; $y++) {
            for ($x = 2; $x -lt 14; $x++) {
                $px = $small.GetPixel($x, $y)
                $r = $px.R / 255.0; $g = $px.G / 255.0; $b = $px.B / 255.0
                $max = [Math]::Max($r, [Math]::Max($g, $b))
                $min = [Math]::Min($r, [Math]::Min($g, $b))
                $sat = if ($max -eq 0) { 0.0 } else { ($max - $min) / $max }
                $lum = 0.299 * $r + 0.587 * $g + 0.114 * $b
                if ($lum -gt 0.22 -and $lum -lt 0.88 -and $sat -gt 0.25) {
                    $score = $sat * (1.0 - [Math]::Abs($lum - 0.58))
                    if ($score -gt $bestScore) {
                        $bestScore = $score
                        $bestR = $px.R; $bestG = $px.G; $bestB = $px.B
                    }
                }
            }
        }
        $small.Dispose()
        $src.Dispose()
        $ms.Dispose()

        # Boost brightness slightly so it pops cleanly on dark glass
        $lumCheck = (0.299 * $bestR + 0.587 * $bestG + 0.114 * $bestB)
        if ($lumCheck -lt 115) {
            $boost = 125.0 / [Math]::Max(30.0, $lumCheck)
            $bestR = [Math]::Min(255, [int]($bestR * $boost))
            $bestG = [Math]::Min(255, [int]($bestG * $boost))
            $bestB = [Math]::Min(255, [int]($bestB * $boost))
        }
        return ('#{0:X2}{1:X2}{2:X2}' -f $bestR, $bestG, $bestB)
    } catch {
        return '#1DB954'
    }
}

# WinRT async helper (STA-safe)
$script:AsTaskGeneric = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
    $_.Name -eq 'AsTask' -and
    $_.GetParameters().Count -eq 1 -and
    $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
})[0]

$script:AsStreamMethod = [System.IO.WindowsRuntimeStreamExtensions].GetMethods() | Where-Object {
    $_.Name -eq 'AsStream' -and
    $_.GetParameters().Count -eq 1 -and
    $_.GetParameters()[0].ParameterType.Name -eq 'IRandomAccessStream'
} | Select-Object -First 1

function Invoke-WinRtAsync {
    param(
        [Parameter(Mandatory)]$WinRtTask,
        [Parameter(Mandatory)][Type]$ResultType,
        [int]$TimeoutMs = 3000
    )
    $asTask = $script:AsTaskGeneric.MakeGenericMethod($ResultType)
    $netTask = $asTask.Invoke($null, @($WinRtTask))
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while (-not $netTask.IsCompleted -and $sw.ElapsedMilliseconds -lt $TimeoutMs) {
        [System.Windows.Forms.Application]::DoEvents()
        Start-Sleep -Milliseconds 10
    }
    if (-not $netTask.IsCompleted) { throw "WinRT async timed out." }
    return $netTask.Result
}

[Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager, Windows.Media.Control, ContentType = WindowsRuntime] | Out-Null
[Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties, Windows.Media.Control, ContentType = WindowsRuntime] | Out-Null
[Windows.Storage.Streams.IRandomAccessStreamWithContentType, Windows.Storage.Streams, ContentType = WindowsRuntime] | Out-Null

$script:SessionManager = Invoke-WinRtAsync `
    -WinRtTask ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager]::RequestAsync()) `
    -ResultType ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager])

function Get-SpotifySession {
    try {
        foreach ($s in $script:SessionManager.GetSessions()) {
            if ($s.SourceAppUserModelId -match 'spotify') { return $s }
        }
    } catch {}
    return $null
}

function Get-SpotifyState {
    $session = Get-SpotifySession
    if ($null -eq $session) {
        return [pscustomobject]@{
            Connected = $false; Title = 'Spotify not playing'; Artist = 'Open Spotify on your PC'
            IsPlaying = $false; Thumbnail = $null; TrackKey = ''
        }
    }
    try {
        $props = Invoke-WinRtAsync -WinRtTask ($session.TryGetMediaPropertiesAsync()) -ResultType ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties])
        $info = $session.GetPlaybackInfo()
        $status = if ($info) { $info.PlaybackStatus.ToString() } else { 'Closed' }
        $title = if ($props.Title) { $props.Title.Trim() } else { '' }
        $artist = if ($props.Artist) { $props.Artist.Trim() } else { '' }
        $album = if ($props.AlbumTitle) { $props.AlbumTitle.Trim() } else { '' }
        return [pscustomobject]@{
            Connected = ($title -ne '')
            Title     = if ($title) { $title } else { 'Nothing playing' }
            Artist    = if ($artist) { $artist } else { 'Spotify' }
            Album     = $album
            IsPlaying = ($status -eq 'Playing')
            Thumbnail = $props.Thumbnail
            TrackKey  = "$title::$artist"
        }
    } catch {
        return [pscustomobject]@{
            Connected = $false; Title = 'Spotify unavailable'; Artist = 'Play a song in Spotify'
            IsPlaying = $false; Thumbnail = $null; TrackKey = ''
        }
    }
}

function Get-ArtworkData($ThumbnailRef) {
    if ($null -eq $ThumbnailRef) { return $null }
    try {
        $winrtStream = Invoke-WinRtAsync -WinRtTask ($ThumbnailRef.OpenReadAsync()) -ResultType ([Windows.Storage.Streams.IRandomAccessStreamWithContentType])
        $netStream = $script:AsStreamMethod.Invoke($null, @($winrtStream))
        $ms = New-Object System.IO.MemoryStream
        $netStream.CopyTo($ms)
        $netStream.Dispose()
        $bytes = $ms.ToArray()
        $ms.Position = 0

        $bmp = New-Object System.Windows.Media.Imaging.BitmapImage
        $bmp.BeginInit()
        $bmp.CacheOption = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
        $bmp.DecodePixelWidth = 180
        $bmp.StreamSource = $ms
        $bmp.EndInit()
        $bmp.Freeze()

        # Zero-cost pre-blurred 12x12 backdrop (replaces heavy 32px live BlurEffect shader -> 0% GPU & 0% CPU blur!)
        $msBlur = New-Object System.IO.MemoryStream(,$bytes)
        $blurBmp = New-Object System.Windows.Media.Imaging.BitmapImage
        $blurBmp.BeginInit()
        $blurBmp.CacheOption = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
        $blurBmp.DecodePixelWidth = 12
        $blurBmp.StreamSource = $msBlur
        $blurBmp.EndInit()
        $blurBmp.Freeze()
        $msBlur.Dispose()
        $ms.Dispose()

        $accent = Get-VibrantAccentFromBytes $bytes
        return [pscustomobject]@{ Image = $bmp; BlurImage = $blurBmp; AccentHex = $accent }
    } catch {
        return $null
    }
}

function Invoke-SpotifyCommand([string]$Action, [long]$SeekTicks = -1) {
    $session = Get-SpotifySession
    $ok = $false
    if ($null -ne $session) {
        try {
            switch ($Action) {
                'PlayPause' { $ok = Invoke-WinRtAsync -WinRtTask ($session.TryTogglePlayPauseAsync()) -ResultType ([bool]) }
                'Next'      { $ok = Invoke-WinRtAsync -WinRtTask ($session.TrySkipNextAsync()) -ResultType ([bool]) }
                'Previous'  { $ok = Invoke-WinRtAsync -WinRtTask ($session.TrySkipPreviousAsync()) -ResultType ([bool]) }
                'Seek'      {
                    if ($SeekTicks -ge 0) {
                        $ok = Invoke-WinRtAsync -WinRtTask ($session.TryChangePlaybackPositionAsync($SeekTicks)) -ResultType ([bool])
                    }
                }
            }
        } catch { $ok = $false }
    }
    if (-not $ok) {
        switch ($Action) {
            'PlayPause' { [Win32Overlay]::SendMediaKey([Win32Overlay]::VK_MEDIA_PLAY_PAUSE) }
            'Next'      { [Win32Overlay]::SendMediaKey([Win32Overlay]::VK_MEDIA_NEXT_TRACK) }
            'Previous'  { [Win32Overlay]::SendMediaKey([Win32Overlay]::VK_MEDIA_PREV_TRACK) }
        }
    }
    $script:TicksSinceLastPoll = 99
}

function Format-TimeSpanShort([TimeSpan]$Ts) {
    if ($Ts.TotalSeconds -lt 0) { $Ts = [TimeSpan]::Zero }
    return "{0}:{1:D2}" -f ([int][Math]::Floor($Ts.TotalMinutes)), $Ts.Seconds
}

function New-TrayIcon([string]$HexColor = '#1DB954') {
    $size = 32
    $bmp = New-Object System.Drawing.Bitmap($size, $size)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.Clear([System.Drawing.Color]::Transparent)
    $clean = $HexColor.TrimStart('#')
    $r = [Convert]::ToByte($clean.Substring(0, 2), 16)
    $gr = [Convert]::ToByte($clean.Substring(2, 2), 16)
    $b = [Convert]::ToByte($clean.Substring(4, 2), 16)
    $accentBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, $r, $gr, $b))
    $g.FillEllipse($accentBrush, 1, 1, $size - 2, $size - 2)
    $playBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 16, 16, 18))
    $pts = @(
        (New-Object System.Drawing.PointF(12.5, 9.0)),
        (New-Object System.Drawing.PointF(12.5, 23.0)),
        (New-Object System.Drawing.PointF(23.5, 16.0))
    )
    $g.FillPolygon($playBrush, $pts)
    $accentBrush.Dispose(); $playBrush.Dispose(); $g.Dispose()
    return [System.Drawing.Icon]::FromHandle($bmp.GetHicon())
}

# Rebuilt Modern Apple-Music / Dynamic-Island Inspired WPF UI
[xml]$xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Spotify Mini Player"
        Width="444"
        SizeToContent="Height"
        WindowStyle="None"
        AllowsTransparency="True"
        Background="Transparent"
        Topmost="True"
        ShowInTaskbar="False"
        ShowActivated="False"
        WindowStartupLocation="Manual"
        ResizeMode="NoResize"
        FontFamily="Segoe UI"
        TextOptions.TextFormattingMode="Display"
        TextOptions.TextRenderingMode="ClearType"
        UseLayoutRounding="True"
        SnapsToDevicePixels="True">
    <Window.Resources>
        <Style x:Key="GhostIconBtn" TargetType="Button">
            <Setter Property="Background" Value="Transparent"/>
            <Setter Property="Foreground" Value="#CCFFFFFF"/>
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="Width" Value="26"/>
            <Setter Property="Height" Value="26"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="bg" Background="{TemplateBinding Background}" CornerRadius="13">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="bg" Property="Background" Value="#28FFFFFF"/>
                                <Setter Property="Foreground" Value="#FFFFFFFF"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <Style x:Key="TransportBtn" TargetType="Button">
            <Setter Property="Background" Value="Transparent"/>
            <Setter Property="Foreground" Value="#E8FFFFFF"/>
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="Width" Value="30"/>
            <Setter Property="Height" Value="30"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="RenderTransformOrigin" Value="0.5,0.5"/>
            <Setter Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="1" ScaleY="1"/></Setter.Value></Setter>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="bg" Background="{TemplateBinding Background}" CornerRadius="15">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="bg" Property="Background" Value="#24FFFFFF"/>
                                <Setter Property="Foreground" Value="#FFFFFFFF"/>
                            </Trigger>
                            <Trigger Property="IsPressed" Value="True">
                                <Setter Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.88" ScaleY="0.88"/></Setter.Value></Setter>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <Style x:Key="PlayPillBtn" TargetType="Button">
            <Setter Property="Background" Value="#FFFFFF"/>
            <Setter Property="Foreground" Value="#101014"/>
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="Width" Value="34"/>
            <Setter Property="Height" Value="34"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="RenderTransformOrigin" Value="0.5,0.5"/>
            <Setter Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="1" ScaleY="1"/></Setter.Value></Setter>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="bg" Background="{TemplateBinding Background}" CornerRadius="17">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="1.08" ScaleY="1.08"/></Setter.Value></Setter>
                            </Trigger>
                            <Trigger Property="IsPressed" Value="True">
                                <Setter Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.92" ScaleY="0.92"/></Setter.Value></Setter>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <Style x:Key="PillBtn" TargetType="Button">
            <Setter Property="Background" Value="#18FFFFFF"/>
            <Setter Property="Foreground" Value="#D8D8E2"/>
            <Setter Property="BorderBrush" Value="#24FFFFFF"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="FontSize" Value="11"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="Padding" Value="9,4"/>
            <Setter Property="Margin" Value="0,0,6,6"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="bg" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="10" Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="bg" Property="Background" Value="#30FFFFFF"/>
                                <Setter Property="Foreground" Value="#FFFFFF"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <Style x:Key="SwatchBtn" TargetType="Button">
            <Setter Property="Width" Value="21"/>
            <Setter Property="Height" Value="21"/>
            <Setter Property="Margin" Value="0,0,7,0"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="BorderThickness" Value="2"/>
            <Setter Property="BorderBrush" Value="Transparent"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="10.5"/>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- Clean Segmented Tab / Option Pill -->
        <Style x:Key="SegmentBtn" TargetType="Button">
            <Setter Property="Background" Value="Transparent"/>
            <Setter Property="Foreground" Value="#A8A8BC"/>
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="FontSize" Value="11"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="Padding" Value="8,6"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="bg" Background="{TemplateBinding Background}" CornerRadius="8" Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter Property="Foreground" Value="#FFFFFF"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- Sleek Rounded Dark Input Box -->
        <Style x:Key="RoundedInput" TargetType="TextBox">
            <Setter Property="Background" Value="#181822"/>
            <Setter Property="Foreground" Value="#FFFFFF"/>
            <Setter Property="CaretBrush" Value="#FFFFFF"/>
            <Setter Property="BorderBrush" Value="#34FFFFFF"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="FontSize" Value="10.5"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="Padding" Value="6,2"/>
            <Setter Property="VerticalContentAlignment" Value="Center"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="TextBox">
                        <Border x:Name="bd" CornerRadius="7" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}">
                            <ScrollViewer x:Name="PART_ContentHost" Margin="2,0" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsKeyboardFocused" Value="True">
                                <Setter TargetName="bd" Property="BorderBrush" Value="#AAFFFFFF"/>
                                <Setter TargetName="bd" Property="Background" Value="#222230"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- Custom Dark Glass Calling-Card ToolTip Style -->
        <Style TargetType="ToolTip">
            <Setter Property="Background" Value="Transparent"/>
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="Padding" Value="0"/>
            <Setter Property="HasDropShadow" Value="False"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="ToolTip">
                        <Border CornerRadius="12" Background="#F6111218" BorderBrush="#4CFFFFFF" BorderThickness="1" Padding="12,9" MaxWidth="270" Margin="4">
                            <ContentPresenter/>
                        </Border>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- Ultra-Slim Modern Pill ScrollBar (replaces Windows' chunky gray scrollbar) -->
        <Style TargetType="ScrollBar">
            <Setter Property="Width" Value="6"/>
            <Setter Property="MinWidth" Value="6"/>
            <Setter Property="Background" Value="Transparent"/>
            <Setter Property="Margin" Value="2,4,0,4"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="ScrollBar">
                        <Grid Background="Transparent">
                            <Border CornerRadius="3" Background="#16FFFFFF" Width="4" HorizontalAlignment="Center"/>
                            <Track x:Name="PART_Track" IsDirectionReversed="True">
                                <Track.Thumb>
                                    <Thumb Cursor="Hand">
                                        <Thumb.Template>
                                            <ControlTemplate TargetType="Thumb">
                                                <Border x:Name="thumbBar" CornerRadius="3" Width="5" Background="#66FFFFFF" HorizontalAlignment="Center"/>
                                                <ControlTemplate.Triggers>
                                                    <Trigger Property="IsMouseOver" Value="True">
                                                        <Setter TargetName="thumbBar" Property="Background" Value="#CCFFFFFF"/>
                                                        <Setter TargetName="thumbBar" Property="Width" Value="6"/>
                                                    </Trigger>
                                                    <Trigger Property="IsDragging" Value="True">
                                                        <Setter TargetName="thumbBar" Property="Background" Value="#FFFFFFFF"/>
                                                        <Setter TargetName="thumbBar" Property="Width" Value="6"/>
                                                    </Trigger>
                                                </ControlTemplate.Triggers>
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
    </Window.Resources>

    <!-- Animated Root -->
    <Grid x:Name="AnimRoot" Margin="10" Opacity="0" RenderTransformOrigin="0.5,0.5">
        <Grid.RenderTransform>
            <TransformGroup>
                <ScaleTransform x:Name="CardScale" ScaleX="1" ScaleY="1"/>
                <TranslateTransform x:Name="CardTranslate" X="0" Y="0"/>
            </TransformGroup>
        </Grid.RenderTransform>

        <!-- Soft outer luminous halo rim -->
        <Border x:Name="OuterFrameBorder" CornerRadius="23" BorderBrush="#48000000" BorderThickness="1.5">
            <!-- Clipped rounded card with dynamic luminous gradient border -->
            <Border x:Name="CardBorder" CornerRadius="21" BorderThickness="1.4" Background="#EB121218">
                <Border.BorderBrush>
                    <LinearGradientBrush x:Name="CardRimBrush" StartPoint="0,0" EndPoint="1,1">
                        <GradientStop x:Name="RimStop1" Color="#CC1DB954" Offset="0.0"/>
                        <GradientStop x:Name="RimStop2" Color="#55FFFFFF" Offset="0.45"/>
                        <GradientStop x:Name="RimStop3" Color="#881DB954" Offset="1.0"/>
                    </LinearGradientBrush>
                </Border.BorderBrush>
                <Grid x:Name="CardInnerGrid">
                    <!-- Canvas reports 0x0 DesiredSize so BackdropClip can NEVER inflate or latch the window height -->
                    <Canvas IsHitTestVisible="False">
                        <Border x:Name="BackdropClip"
                                Width="{Binding ActualWidth, ElementName=ForegroundGrid}"
                                Height="{Binding ActualHeight, ElementName=ForegroundGrid}"
                                CornerRadius="20" ClipToBounds="True">
                            <Grid>
                                <Image x:Name="BackdropImage" Stretch="UniformToFill" HorizontalAlignment="Center" VerticalAlignment="Center" Opacity="0.82" RenderTransformOrigin="0.5,0.5" RenderOptions.BitmapScalingMode="HighQuality">
                                    <Image.RenderTransform>
                                        <ScaleTransform ScaleX="1.25" ScaleY="1.25"/>
                                    </Image.RenderTransform>
                                </Image>
                                <!-- Rich dark glass scrim (light enough for Album Blur to shine through on Island Mode) -->
                                <Border x:Name="BackdropScrim">
                                    <Border.Background>
                                        <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
                                            <GradientStop Color="#4D101016" Offset="0.0"/>
                                            <GradientStop Color="#880D0E14" Offset="0.60"/>
                                            <GradientStop Color="#B8090A10" Offset="1.0"/>
                                        </LinearGradientBrush>
                                    </Border.Background>
                                </Border>
                            </Grid>
                        </Border>
                        <!-- Polished top specular glass sheen + ambient corner neon glow -->
                        <Border x:Name="GlassSheen"
                                Width="{Binding ActualWidth, ElementName=ForegroundGrid}"
                                Height="{Binding ActualHeight, ElementName=ForegroundGrid}"
                                CornerRadius="20" ClipToBounds="True">
                            <Grid>
                                <Border Height="54" VerticalAlignment="Top">
                                    <Border.Background>
                                        <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
                                            <GradientStop Color="#22FFFFFF" Offset="0.0"/>
                                            <GradientStop Color="#00FFFFFF" Offset="1.0"/>
                                        </LinearGradientBrush>
                                    </Border.Background>
                                </Border>
                                <Ellipse Width="190" Height="190" HorizontalAlignment="Left" VerticalAlignment="Top" Margin="-75,-85,0,0">
                                    <Ellipse.Fill>
                                        <RadialGradientBrush>
                                            <GradientStop x:Name="CornerGlowStart" Color="#441DB954" Offset="0.0"/>
                                            <GradientStop x:Name="CornerGlowEnd" Color="#001DB954" Offset="1.0"/>
                                        </RadialGradientBrush>
                                    </Ellipse.Fill>
                                </Ellipse>
                            </Grid>
                        </Border>
                    </Canvas>

                    <Grid x:Name="ForegroundGrid" VerticalAlignment="Top">
                        <Grid.RowDefinitions>
                            <RowDefinition Height="Auto"/>
                            <RowDefinition Height="Auto"/>
                            <RowDefinition Height="Auto"/>
                            <RowDefinition Height="Auto"/>
                            <RowDefinition Height="Auto"/>
                            <RowDefinition Height="Auto"/>
                        </Grid.RowDefinitions>

                    <!-- Micro Pill View (Dynamic Island collapsed state: hover or new song expands smoothly) -->
                    <Grid x:Name="MicroPillView" Grid.Row="0" Visibility="Collapsed" Margin="10,7,14,7">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="Auto"/>
                            <ColumnDefinition Width="Auto"/>
                            <ColumnDefinition Width="*"/>
                        </Grid.ColumnDefinitions>
                        <Border Grid.Column="0" Width="30" Height="30" CornerRadius="8" Background="#25252E" BorderBrush="#55FFFFFF" BorderThickness="1" VerticalAlignment="Center">
                            <Border x:Name="MicroArtCanvas" CornerRadius="7" RenderOptions.BitmapScalingMode="HighQuality">
                                <Border.Background>
                                    <ImageBrush x:Name="MicroArtBrush" Stretch="UniformToFill"/>
                                </Border.Background>
                            </Border>
                        </Border>
                        <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center" Height="12" Margin="9,0,9,0">
                            <Border x:Name="MicroBar1" Width="2.2" Height="12" CornerRadius="1.1" Background="#1DB954" VerticalAlignment="Bottom" Margin="0,0,1.8,0" RenderTransformOrigin="0.5,1"><Border.RenderTransform><ScaleTransform x:Name="MicroScale1" ScaleY="0.3"/></Border.RenderTransform></Border>
                            <Border x:Name="MicroBar2" Width="2.2" Height="12" CornerRadius="1.1" Background="#1DB954" VerticalAlignment="Bottom" Margin="0,0,1.8,0" RenderTransformOrigin="0.5,1"><Border.RenderTransform><ScaleTransform x:Name="MicroScale2" ScaleY="0.7"/></Border.RenderTransform></Border>
                            <Border x:Name="MicroBar3" Width="2.2" Height="12" CornerRadius="1.1" Background="#1DB954" VerticalAlignment="Bottom" Margin="0,0,1.8,0" RenderTransformOrigin="0.5,1"><Border.RenderTransform><ScaleTransform x:Name="MicroScale3" ScaleY="0.9"/></Border.RenderTransform></Border>
                            <Border x:Name="MicroBar4" Width="2.2" Height="12" CornerRadius="1.1" Background="#1DB954" VerticalAlignment="Bottom" Margin="0,0,1.8,0" RenderTransformOrigin="0.5,1"><Border.RenderTransform><ScaleTransform x:Name="MicroScale4" ScaleY="0.5"/></Border.RenderTransform></Border>
                            <Border x:Name="MicroBar5" Width="2.2" Height="12" CornerRadius="1.1" Background="#1DB954" VerticalAlignment="Bottom" RenderTransformOrigin="0.5,1"><Border.RenderTransform><ScaleTransform x:Name="MicroScale5" ScaleY="0.6"/></Border.RenderTransform></Border>
                        </StackPanel>
                        <TextBlock x:Name="MicroPillText" Grid.Column="2" Text="Spotify Mini Player" FontSize="12.5" FontWeight="SemiBold" Foreground="#FFFFFF" TextTrimming="CharacterEllipsis" VerticalAlignment="Center"/>
                    </Grid>

                    <!-- Row 1: Glowing Artwork + Title/Artist + Spectrum + Controls -->
                    <Grid x:Name="FullPlayerHeader" Grid.Row="1" Margin="14,14,12,8">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="Auto"/>
                            <ColumnDefinition Width="*"/>
                        </Grid.ColumnDefinitions>

                        <!-- Breathing Neon Halo + Rounded Album Art -->
                        <Grid x:Name="ArtSlot" Grid.Column="0" Width="74" Height="74" VerticalAlignment="Center">
                            <Ellipse x:Name="ArtGlowHalo" Width="88" Height="88" Margin="-7" IsHitTestVisible="False" Opacity="0.7" RenderTransformOrigin="0.5,0.5">
                                <Ellipse.RenderTransform>
                                    <ScaleTransform x:Name="ArtGlowScale" ScaleX="1" ScaleY="1"/>
                                </Ellipse.RenderTransform>
                                <Ellipse.Fill>
                                    <RadialGradientBrush>
                                        <GradientStop x:Name="ArtGlowStart" Color="#771DB954" Offset="0.0"/>
                                        <GradientStop x:Name="ArtGlowEnd" Color="#001DB954" Offset="1.0"/>
                                    </RadialGradientBrush>
                                </Ellipse.Fill>
                            </Ellipse>
                            <Border x:Name="ArtFrame" Width="70" Height="70" CornerRadius="14" Background="#25252E" BorderBrush="#66FFFFFF" BorderThickness="1.5" VerticalAlignment="Center" HorizontalAlignment="Center" RenderTransformOrigin="0.5,0.5">
                                <Border.RenderTransform>
                                    <ScaleTransform x:Name="ArtScale" ScaleX="1" ScaleY="1"/>
                                </Border.RenderTransform>
                                <Grid>
                                    <Path x:Name="ArtPlaceholder" Data="M12,3 L12,13.55 C11.41,13.21 10.73,13 10,13 C7.79,13 6,14.79 6,17 C6,19.21 7.79,21 10,21 C12.21,21 14,19.21 14,17 L14,7 L18,7 L18,3 L12,3 Z"
                                          Fill="#777786" Stretch="Uniform" Width="26" Height="26" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                                    <Border x:Name="ArtworkImage" CornerRadius="12.5" RenderOptions.BitmapScalingMode="HighQuality">
                                        <Border.Background>
                                            <ImageBrush x:Name="MainArtBrush" Stretch="UniformToFill"/>
                                        </Border.Background>
                                    </Border>
                                </Grid>
                            </Border>
                        </Grid>

                        <!-- Track Info + Spectrum + Controls -->
                        <Grid Grid.Column="1" Margin="13,0,0,0" VerticalAlignment="Center">
                            <Grid.RowDefinitions>
                                <RowDefinition Height="Auto"/>
                                <RowDefinition Height="Auto"/>
                            </Grid.RowDefinitions>

                            <!-- Top: Track Title/Artist + 9-Bar Neon Spectrum + Quick Actions -->
                            <Grid Grid.Row="0">
                                <Grid.ColumnDefinitions>
                                    <ColumnDefinition Width="*"/>
                                    <ColumnDefinition Width="Auto"/>
                                </Grid.ColumnDefinitions>

                                <StackPanel x:Name="TrackInfoPanel" Grid.Column="0" Margin="0,0,6,0">
                                    <StackPanel.RenderTransform>
                                        <TranslateTransform x:Name="TrackInfoTranslate" X="0" Y="0"/>
                                    </StackPanel.RenderTransform>
                                    <TextBlock x:Name="TitleText" Text="Spotify Mini Player" FontSize="15" FontWeight="Bold" Foreground="#FFFFFF" TextTrimming="CharacterEllipsis" Cursor="Hand" ToolTip="Click to open song in Spotify"/>
                                    <Grid VerticalAlignment="Center" Margin="0,2,0,0">
                                        <Grid.ColumnDefinitions>
                                            <ColumnDefinition Width="Auto"/>
                                            <ColumnDefinition Width="*"/>
                                        </Grid.ColumnDefinitions>
                                        <!-- Flashy 7-Bar Real-Time Beat-Reactive Audio Spectrum Wave -->
                                        <StackPanel x:Name="SpectrumPanel" Grid.Column="0" Orientation="Horizontal" VerticalAlignment="Bottom" Height="12" Margin="0,0,8,1">
                                            <Border x:Name="EqBar1" Width="2.2" Height="12" CornerRadius="1.1" Background="#1DB954" VerticalAlignment="Bottom" Margin="0,0,1.8,0" RenderTransformOrigin="0.5,1"><Border.RenderTransform><ScaleTransform x:Name="EqScale1" ScaleY="0.28"/></Border.RenderTransform></Border>
                                            <Border x:Name="EqBar2" Width="2.2" Height="12" CornerRadius="1.1" Background="#1DB954" VerticalAlignment="Bottom" Margin="0,0,1.8,0" RenderTransformOrigin="0.5,1"><Border.RenderTransform><ScaleTransform x:Name="EqScale2" ScaleY="0.65"/></Border.RenderTransform></Border>
                                            <Border x:Name="EqBar3" Width="2.2" Height="12" CornerRadius="1.1" Background="#1DB954" VerticalAlignment="Bottom" Margin="0,0,1.8,0" RenderTransformOrigin="0.5,1"><Border.RenderTransform><ScaleTransform x:Name="EqScale3" ScaleY="0.92"/></Border.RenderTransform></Border>
                                            <Border x:Name="EqBar4" Width="2.2" Height="12" CornerRadius="1.1" Background="#1DB954" VerticalAlignment="Bottom" Margin="0,0,1.8,0" RenderTransformOrigin="0.5,1"><Border.RenderTransform><ScaleTransform x:Name="EqScale4" ScaleY="0.50"/></Border.RenderTransform></Border>
                                            <Border x:Name="EqBar5" Width="2.2" Height="12" CornerRadius="1.1" Background="#1DB954" VerticalAlignment="Bottom" Margin="0,0,1.8,0" RenderTransformOrigin="0.5,1"><Border.RenderTransform><ScaleTransform x:Name="EqScale5" ScaleY="0.80"/></Border.RenderTransform></Border>
                                            <Border x:Name="EqBar6" Width="2.2" Height="12" CornerRadius="1.1" Background="#1DB954" VerticalAlignment="Bottom" Margin="0,0,1.8,0" RenderTransformOrigin="0.5,1"><Border.RenderTransform><ScaleTransform x:Name="EqScale6" ScaleY="0.40"/></Border.RenderTransform></Border>
                                            <Border x:Name="EqBar7" Width="2.2" Height="12" CornerRadius="1.1" Background="#1DB954" VerticalAlignment="Bottom" RenderTransformOrigin="0.5,1"><Border.RenderTransform><ScaleTransform x:Name="EqScale7" ScaleY="0.60"/></Border.RenderTransform></Border>
                                        </StackPanel>
                                        <TextBlock x:Name="ArtistText" Grid.Column="1" Text="Waiting for Spotify..." FontSize="12" Foreground="#D0D0DC" TextTrimming="CharacterEllipsis" VerticalAlignment="Center" Cursor="Hand" ToolTip="Click to open artist in Spotify"/>
                                    </Grid>
                                </StackPanel>

                                <!-- Subtle Quick Actions + Always-Handy Favorite Heart -->
                                <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Top">
                                    <Button x:Name="LikeBtn" Style="{StaticResource GhostIconBtn}" ToolTip="Save to Liked Songs (requires Spotify login)" Margin="0,0,2,0">
                                        <Grid>
                                            <Path x:Name="HeartOutline" Data="M16.5,3 C14.76,3 13.09,3.81 12,5.09 C10.91,3.81 9.24,3 7.5,3 C4.42,3 2,5.42 2,8.5 C2,12.28 5.4,15.36 10.55,20.04 L12,21.35 L13.45,20.03 C18.6,15.36 22,12.28 22,8.5 C22,5.42 19.58,3 16.5,3 Z M12.1,18.55 L12,18.65 L11.9,18.55 C7.14,14.24 4,11.39 4,8.5 C4,6.5 5.5,5 7.5,5 C9.04,5 10.54,5.99 11.07,7.36 L12.94,7.36 C13.46,5.99 14.96,5 16.5,5 C18.5,5 20,6.5 20,8.5 C20,11.39 16.86,14.24 12.1,18.55 Z"
                                                  Fill="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}" Stretch="Uniform" Width="13" Height="13"/>
                                            <Path x:Name="HeartFilled" Data="M12,21.35 L10.55,20.03 C5.4,15.36 2,12.28 2,8.5 C2,5.42 4.42,3 7.5,3 C9.24,3 10.91,3.81 12,5.09 C13.09,3.81 14.76,3 16.5,3 C19.58,3 22,5.42 22,8.5 C22,12.28 18.6,15.36 13.45,20.04 L12,21.35 Z"
                                                  Fill="#1DB954" Stretch="Uniform" Width="13" Height="13" Visibility="Collapsed"/>
                                        </Grid>
                                    </Button>
                                    <StackPanel x:Name="QuickActions" Orientation="Horizontal" VerticalAlignment="Top" Opacity="0.35">
                                        <Button x:Name="CustomizeBtn" Style="{StaticResource GhostIconBtn}" ToolTip="Customize look &amp; animations">
                                            <Path Data="M12,3 C7.03,3 3,7.03 3,12 C3,16.97 7.03,21 12,21 C12.83,21 13.5,20.33 13.5,19.5 C13.5,19.11 13.35,18.76 13.11,18.49 C12.88,18.23 12.73,17.88 12.73,17.5 C12.73,16.67 13.4,16 14.23,16 L16,16 C18.76,16 21,13.76 21,11 C21,6.58 16.97,3 12,3 Z M6.5,12 C5.67,12 5,11.33 5,10.5 C5,9.67 5.67,9 6.5,9 C7.33,9 8,9.67 8,10.5 C8,11.33 7.33,12 6.5,12 Z M9.5,8 C8.67,8 8,7.33 8,6.5 C8,5.67 8.67,5 9.5,5 C10.33,5 11,5.67 11,6.5 C11,7.33 10.33,8 9.5,8 Z M14.5,8 C13.67,8 13,7.33 13,6.5 C13,5.67 13.67,5 14.5,5 C15.33,5 16,5.67 16,6.5 C16,7.33 15.33,8 14.5,8 Z M17.5,12 C16.67,12 16,11.33 16,10.5 C16,9.67 16.67,9 17.5,9 C18.33,9 19,9.67 19,10.5 C19,11.33 18.33,12 17.5,12 Z"
                                                  Fill="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}" Stretch="Uniform" Width="12.5" Height="12.5"/>
                                        </Button>
                                        <Button x:Name="PinBtn" Style="{StaticResource GhostIconBtn}" ToolTip="Pin on screen">
                                            <Path Data="M16,12 L16,4 L17,4 L17,2 L7,2 L7,4 L8,4 L8,12 L6,14 L6,16 L11.2,16 L11.2,22 L12.8,22 L12.8,16 L18,16 L18,14 L16,12 Z"
                                                  Fill="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}" Stretch="Uniform" Width="11.5" Height="11.5"/>
                                        </Button>
                                        <Button x:Name="CloseBtn" Style="{StaticResource GhostIconBtn}" ToolTip="Hide">
                                            <Path Data="M19,6.41 L17.59,5 L12,10.59 L6.41,5 L5,6.41 L10.59,12 L5,17.59 L6.41,19 L12,13.41 L17.59,19 L19,17.59 L13.41,12 Z"
                                                  Fill="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}" Stretch="Uniform" Width="10.5" Height="10.5"/>
                                        </Button>
                                    </StackPanel>
                                </StackPanel>
                            </Grid>

                            <!-- Bottom: Compact Transport + Inline Spotify Volume -->
                            <Grid Grid.Row="1" Margin="0,8,0,0">
                                <Grid.ColumnDefinitions>
                                    <ColumnDefinition Width="Auto"/>
                                    <ColumnDefinition Width="*"/>
                                </Grid.ColumnDefinitions>

                                <StackPanel Grid.Column="0" Orientation="Horizontal" VerticalAlignment="Center">
                                    <Button x:Name="ShuffleBtn" Style="{StaticResource GhostIconBtn}" Width="24" Height="24" ToolTip="Shuffle" Margin="0,0,2,0">
                                        <Path Data="M10.59,9.17 L5.41,4 L4,5.41 L9.17,10.58 L10.59,9.17 Z M14.5,4 L16.54,6.04 L4,18.59 L5.41,20 L17.96,7.46 L20,9.5 L20,4 L14.5,4 Z M14.83,13.41 L13.42,14.82 L16.55,17.95 L14.5,20 L20,20 L20,14.5 L17.96,16.54 L14.83,13.41 Z"
                                              Fill="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}" Stretch="Uniform" Width="11.5" Height="11.5"/>
                                    </Button>
                                    <Button x:Name="PrevBtn" Style="{StaticResource TransportBtn}" ToolTip="Previous">
                                        <Path Data="M6,6 L8,6 L8,18 L6,18 Z M9.5,12 L18,18 L18,6 Z"
                                              Fill="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}" Stretch="Uniform" Width="12" Height="12"/>
                                    </Button>
                                    <Button x:Name="PlayPauseBtn" Style="{StaticResource PlayPillBtn}" Margin="5,0,5,0" ToolTip="Play / Pause">
                                        <Grid>
                                            <Path x:Name="PlayGlyph" Data="M8,5 L8,19 L19,12 Z" Fill="#0E0E10" Stretch="Uniform" Width="12" Height="12" Margin="2,0,0,0"/>
                                            <Path x:Name="PauseGlyph" Data="M6,19 L10,19 L10,5 L6,5 Z M14,5 L14,19 L18,19 L18,5 Z" Fill="#0E0E10" Stretch="Uniform" Width="11" Height="11" Visibility="Collapsed"/>
                                        </Grid>
                                    </Button>
                                    <Button x:Name="NextBtn" Style="{StaticResource TransportBtn}" ToolTip="Next">
                                        <Path Data="M6,18 L14.5,12 L6,6 Z M16,6 L16,18 L18,18 L18,6 Z"
                                              Fill="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}" Stretch="Uniform" Width="12" Height="12"/>
                                    </Button>
                                    <Button x:Name="RepeatBtn" Style="{StaticResource GhostIconBtn}" Width="24" Height="24" ToolTip="Repeat" Margin="2,0,0,0">
                                        <Grid>
                                            <Path Data="M7,7 L17,7 L17,10 L21,6 L17,2 L17,5 L5,5 L5,11 L7,11 Z M17,17 L7,17 L7,14 L3,18 L7,22 L7,19 L19,19 L19,13 L17,13 Z"
                                                  Fill="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}" Stretch="Uniform" Width="11.5" Height="11.5"/>
                                            <TextBlock x:Name="RepeatOneBadge" Text="1" FontSize="7.5" FontWeight="ExtraBold" Foreground="#1DB954" HorizontalAlignment="Right" VerticalAlignment="Top" Margin="0,-1,1,0" Visibility="Collapsed"/>
                                        </Grid>
                                    </Button>
                                </StackPanel>

                                <!-- Sleek Inline Spotify Volume Control -->
                                <Grid x:Name="VolumeContainer" Grid.Column="1" Margin="14,0,2,0" VerticalAlignment="Center" Opacity="0.72">
                                    <Grid.ColumnDefinitions>
                                        <ColumnDefinition Width="Auto"/>
                                        <ColumnDefinition Width="*"/>
                                        <ColumnDefinition Width="30"/>
                                    </Grid.ColumnDefinitions>
                                    <Button x:Name="MuteBtn" Grid.Column="0" Style="{StaticResource GhostIconBtn}" Width="22" Height="22" ToolTip="Mute / Unmute Spotify" Margin="0,0,4,0">
                                        <Grid>
                                            <Path x:Name="VolOnGlyph" Data="M3,9 L3,15 L7,15 L12,20 L12,4 L7,9 Z M16.5,12 C16.5,10.23 15.48,8.71 14,7.97 L14,16.02 C15.48,15.29 16.5,13.77 16.5,12 Z M14,3.23 L14,5.29 C16.89,6.15 19,8.83 19,12 C19,15.17 16.89,17.85 14,18.71 L14,20.77 C18.01,19.86 21,16.28 21,12 C21,7.72 18.01,4.14 14,3.23 Z"
                                                  Fill="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}" Stretch="Uniform" Width="12" Height="12"/>
                                            <Path x:Name="VolMuteGlyph" Data="M16.5,12 C16.5,10.23 15.48,8.71 14,7.97 L14,10.18 L16.45,12.63 C16.48,12.43 16.5,12.22 16.5,12 Z M19,12 C19,12.94 18.8,13.82 18.46,14.64 L19.97,16.15 C20.63,14.91 21,13.5 21,12 C21,7.72 18.01,4.14 14,3.23 L14,5.29 C16.89,6.15 19,8.83 19,12 Z M4.27,3 L3,4.27 L7.73,9 L3,9 L3,15 L7,15 L12,20 L12,13.27 L16.25,17.52 C15.58,18.04 14.83,18.45 14,18.7 L14,20.76 C15.38,20.45 16.63,19.81 17.69,18.95 L19.73,21 L21,19.73 L12,10.73 L4.27,3 Z M12,4 L9.91,6.09 L12,8.18 L12,4 Z"
                                                  Fill="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}" Stretch="Uniform" Width="12" Height="12" Visibility="Collapsed"/>
                                        </Grid>
                                    </Button>
                                    <Grid x:Name="VolumeHitArea" Grid.Column="1" Height="16" Background="Transparent" Cursor="Hand" VerticalAlignment="Center" ToolTip="Spotify Mixer Volume">
                                        <Border x:Name="VolumeTrackBg" Height="4" CornerRadius="2" Background="#36FFFFFF" VerticalAlignment="Center"/>
                                        <Border x:Name="VolumeFill" Height="4" CornerRadius="2" Background="#1DB954" HorizontalAlignment="Left" VerticalAlignment="Center" Width="0"/>
                                        <Ellipse x:Name="VolumeDot" Width="9" Height="9" Fill="#FFFFFF" Stroke="#1DB954" StrokeThickness="1.5" HorizontalAlignment="Left" VerticalAlignment="Center" Margin="-4.5,0,0,0" IsHitTestVisible="False"/>
                                    </Grid>
                                    <TextBlock x:Name="VolumePercentText" Grid.Column="2" Text="100%" FontSize="10" FontWeight="SemiBold" Foreground="#C4C4D0" HorizontalAlignment="Right" VerticalAlignment="Center"/>
                                </Grid>
                            </Grid>
                        </Grid>
                    </Grid>

                    <!-- Row 2: Luminous Gradient Seekable Song Progress Bar -->
                    <Grid x:Name="FullProgressRow" Grid.Row="2" Margin="14,3,14,12">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="30"/>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="30"/>
                        </Grid.ColumnDefinitions>
                        <TextBlock x:Name="ElapsedTimeText" Grid.Column="0" Text="0:00" FontSize="10.5" FontWeight="SemiBold" Foreground="#C8C8D6" HorizontalAlignment="Left" VerticalAlignment="Center"/>
                        <Grid x:Name="ProgressHitArea" Grid.Column="1" Height="18" Margin="6,0,6,0" Background="Transparent" Cursor="Hand" VerticalAlignment="Center" ToolTip="Click or drag to seek">
                            <Border x:Name="ProgressTrackBg" Height="5" CornerRadius="2.5" Background="#34FFFFFF" VerticalAlignment="Center"/>
                            <Border x:Name="ProgressFill" Height="5" CornerRadius="2.5" HorizontalAlignment="Left" VerticalAlignment="Center" Width="0">
                                <Border.Background>
                                    <LinearGradientBrush StartPoint="0,0" EndPoint="1,0">
                                        <GradientStop x:Name="ProgGrad1" Color="#1DB954" Offset="0.0"/>
                                        <GradientStop x:Name="ProgGrad2" Color="#88FFBC" Offset="1.0"/>
                                    </LinearGradientBrush>
                                </Border.Background>
                            </Border>
                            <!-- Glowing playhead ring + crisp dot -->
                            <Grid x:Name="ProgressDot" Width="16" Height="16" HorizontalAlignment="Left" VerticalAlignment="Center" Margin="-8,0,0,0" IsHitTestVisible="False">
                                <Ellipse x:Name="ProgressDotHalo" Width="16" Height="16" Fill="#441DB954"/>
                                <Ellipse x:Name="ProgressDotCore" Width="10" Height="10" Fill="#FFFFFF" Stroke="#1DB954" StrokeThickness="2"/>
                            </Grid>
                        </Grid>
                        <TextBlock x:Name="TotalTimeText" Grid.Column="2" Text="0:00" FontSize="10.5" FontWeight="SemiBold" Foreground="#C8C8D6" HorizontalAlignment="Right" VerticalAlignment="Center"/>
                    </Grid>

                    <!-- Row 3: Concert-Style 2-Line Live Synced Lyrics with Kinetic Word-FX -->
                    <Border x:Name="LyricsSection" Grid.Row="3" Visibility="Collapsed" BorderBrush="#1EFFFFFF" BorderThickness="0,1,0,0" Padding="14,10,16,12" Background="#1C000000">
                        <Grid>
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="Auto"/>
                                <ColumnDefinition Width="*"/>
                            </Grid.ColumnDefinitions>
                            <Border x:Name="LyricAccentBar" Grid.Column="0" Width="3" CornerRadius="1.5" Background="#1DB954" Margin="0,2,10,2" RenderTransformOrigin="0.5,0.5">
                                <Border.RenderTransform>
                                    <ScaleTransform x:Name="LyricBarScale" ScaleX="1" ScaleY="1"/>
                                </Border.RenderTransform>
                            </Border>
                            <StackPanel x:Name="LyricsTextPanel" Grid.Column="1">
                                <Grid x:Name="LyricLine1Wrap" RenderTransformOrigin="0,0.5">
                                    <Grid.RenderTransform>
                                        <TranslateTransform x:Name="LyricLine1Trans" X="0" Y="0"/>
                                    </Grid.RenderTransform>
                                    <WrapPanel x:Name="LyricWordPanel" Orientation="Horizontal" Visibility="Collapsed"/>
                                    <TextBlock x:Name="LyricLine1" Text="" FontSize="13.5" FontWeight="Bold" Foreground="#FFFFFF" TextTrimming="CharacterEllipsis" LineHeight="19"/>
                                </Grid>
                                <TextBlock x:Name="LyricLine2" Text="" FontSize="11.5" Foreground="#A4A4B6" TextTrimming="CharacterEllipsis" Margin="0,3,0,0" LineHeight="16"/>
                            </StackPanel>
                        </Grid>
                    </Border>

                    <!-- Row 4: Modern 4-Tab Customize Drawer (clean, intuitive, zero clutter) -->
                    <Border x:Name="CustomizeDrawer" Grid.Row="4" Visibility="Collapsed" BorderBrush="#22FFFFFF" BorderThickness="0,1,0,0" Padding="12,10,12,10" Background="#CC0B0C11" CornerRadius="0,0,19,19">
                        <StackPanel>
                            <!-- Sleek 4-Tab Segmented Switcher -->
                            <Border CornerRadius="11" Background="#16FFFFFF" BorderBrush="#1FFFFFFF" BorderThickness="1" Padding="3" Margin="0,0,0,10">
                                <Grid>
                                    <Grid.ColumnDefinitions>
                                        <ColumnDefinition Width="*"/>
                                        <ColumnDefinition Width="*"/>
                                        <ColumnDefinition Width="*"/>
                                        <ColumnDefinition Width="*"/>
                                    </Grid.ColumnDefinitions>
                                    <Button x:Name="TabLookBtn" Grid.Column="0" Style="{StaticResource SegmentBtn}" Content="Style" Padding="4,6"/>
                                    <Button x:Name="TabLyricsBtn" Grid.Column="1" Style="{StaticResource SegmentBtn}" Content="Lyrics &amp; FX" Padding="4,6"/>
                                    <Button x:Name="TabLayoutBtn" Grid.Column="2" Style="{StaticResource SegmentBtn}" Content="Layout" Padding="4,6"/>
                                    <Button x:Name="TabFeaturesBtn" Grid.Column="3" Style="{StaticResource SegmentBtn}" Content="Gaming" Padding="4,6"/>
                                </Grid>
                            </Border>

                            <ScrollViewer MaxHeight="330" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled" Padding="0,0,4,0">
                                <Grid>
                                    <!-- TAB 1: STYLE (Card Surface, Tint, Opacity & Colors) -->
                                    <StackPanel x:Name="PanelLook" Visibility="Visible">
                                        <!-- Surface & Transparency Card -->
                                        <Border CornerRadius="12" Background="#12FFFFFF" BorderBrush="#1CFFFFFF" BorderThickness="1" Padding="11,9" Margin="0,0,0,8">
                                            <StackPanel>
                                                <TextBlock Text="CARD STYLE" FontSize="9.5" FontWeight="Bold" Foreground="#9A9AB0" Margin="0,0,0,7"/>
                                                <WrapPanel x:Name="ThemePillPanel" Margin="0,0,0,4"/>

                                                <!-- Highlighted BG Tint Slider -->
                                                <Border x:Name="TransparentSliderBox" Visibility="Visible" CornerRadius="9" BorderBrush="#701DB954" BorderThickness="1" Background="#241DB954" Padding="9,6" Margin="0,2,0,8">
                                                    <Grid>
                                                        <Grid.ColumnDefinitions>
                                                            <ColumnDefinition Width="62"/>
                                                            <ColumnDefinition Width="*"/>
                                                            <ColumnDefinition Width="34"/>
                                                        </Grid.ColumnDefinitions>
                                                        <TextBlock Grid.Column="0" Text="BG TINT" FontSize="9.5" FontWeight="Bold" Foreground="#FFFFFF" VerticalAlignment="Center"/>
                                                        <Grid x:Name="TintHitArea" Grid.Column="1" Height="16" Background="Transparent" Cursor="Hand" VerticalAlignment="Center">
                                                            <Border Height="4.5" CornerRadius="2.25" Background="#48FFFFFF" VerticalAlignment="Center"/>
                                                            <Border x:Name="TintFill" Height="4.5" CornerRadius="2.25" Background="#1DB954" HorizontalAlignment="Left" VerticalAlignment="Center" Width="0"/>
                                                            <Ellipse x:Name="TintDot" Width="10" Height="10" Fill="#FFFFFF" Stroke="#1DB954" StrokeThickness="1.8" HorizontalAlignment="Left" VerticalAlignment="Center" Margin="-5,0,0,0" IsHitTestVisible="False"/>
                                                        </Grid>
                                                        <TextBlock x:Name="TintPercentText" Grid.Column="2" Text="85%" FontSize="10.5" FontWeight="Bold" Foreground="#FFFFFF" HorizontalAlignment="Right" VerticalAlignment="Center"/>
                                                    </Grid>
                                                </Border>

                                                <!-- Overall Opacity Slider -->
                                                <Grid Margin="2,0,2,1">
                                                    <Grid.ColumnDefinitions>
                                                        <ColumnDefinition Width="62"/>
                                                        <ColumnDefinition Width="*"/>
                                                        <ColumnDefinition Width="34"/>
                                                    </Grid.ColumnDefinitions>
                                                    <TextBlock Grid.Column="0" Text="OPACITY" FontSize="9.5" FontWeight="Bold" Foreground="#9A9AB0" VerticalAlignment="Center"/>
                                                    <Grid x:Name="OpacityHitArea" Grid.Column="1" Height="16" Background="Transparent" Cursor="Hand" VerticalAlignment="Center">
                                                        <Border Height="4.5" CornerRadius="2.25" Background="#36FFFFFF" VerticalAlignment="Center"/>
                                                        <Border x:Name="OpacityFill" Height="4.5" CornerRadius="2.25" Background="#1DB954" HorizontalAlignment="Left" VerticalAlignment="Center" Width="0"/>
                                                        <Ellipse x:Name="OpacityDot" Width="10" Height="10" Fill="#FFFFFF" Stroke="#1DB954" StrokeThickness="1.8" HorizontalAlignment="Left" VerticalAlignment="Center" Margin="-5,0,0,0" IsHitTestVisible="False"/>
                                                    </Grid>
                                                    <TextBlock x:Name="OpacityPercentText" Grid.Column="2" Text="100%" FontSize="10.5" FontWeight="SemiBold" Foreground="#D4D4E2" HorizontalAlignment="Right" VerticalAlignment="Center"/>
                                                </Grid>
                                            </StackPanel>
                                        </Border>

                                        <!-- Colors Card -->
                                        <Border CornerRadius="12" Background="#12FFFFFF" BorderBrush="#1CFFFFFF" BorderThickness="1" Padding="11,9" Margin="0,0,0,2">
                                            <StackPanel>
                                                <TextBlock Text="ACCENT COLOR" FontSize="9.5" FontWeight="Bold" Foreground="#9A9AB0" Margin="0,0,0,7"/>
                                                <Grid Margin="0,0,0,10">
                                                    <Grid.ColumnDefinitions>
                                                        <ColumnDefinition Width="*"/>
                                                        <ColumnDefinition Width="Auto"/>
                                                    </Grid.ColumnDefinitions>
                                                    <WrapPanel x:Name="SwatchPanel" Grid.Column="0" VerticalAlignment="Center"/>
                                                    <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center" Margin="6,0,0,0">
                                                        <Button x:Name="AccentPickerBtn" Style="{StaticResource PillBtn}" Content="+" Padding="7,2" Margin="0,0,5,0"/>
                                                        <TextBox x:Name="AccentHexBox" Style="{StaticResource RoundedInput}" Width="66" Height="23"/>
                                                    </StackPanel>
                                                </Grid>

                                                <Border Height="1" Background="#18FFFFFF" Margin="0,0,0,9"/>

                                                <TextBlock Text="LYRICS COLOR" FontSize="9.5" FontWeight="Bold" Foreground="#9A9AB0" Margin="0,0,0,7"/>
                                                <Grid>
                                                    <Grid.ColumnDefinitions>
                                                        <ColumnDefinition Width="*"/>
                                                        <ColumnDefinition Width="Auto"/>
                                                    </Grid.ColumnDefinitions>
                                                    <WrapPanel x:Name="TextSwatchPanel" Grid.Column="0" VerticalAlignment="Center"/>
                                                    <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center" Margin="6,0,0,0">
                                                        <Button x:Name="TextPickerBtn" Style="{StaticResource PillBtn}" Content="+" Padding="7,2" Margin="0,0,5,0"/>
                                                        <TextBox x:Name="TextHexBox" Style="{StaticResource RoundedInput}" Width="66" Height="23"/>
                                                    </StackPanel>
                                                </Grid>

                                                <Border Height="1" Background="#18FFFFFF" Margin="0,9,0,8"/>

                                                <Grid Margin="0,0,0,6">
                                                    <Grid.ColumnDefinitions>
                                                        <ColumnDefinition Width="*"/>
                                                        <ColumnDefinition Width="Auto"/>
                                                    </Grid.ColumnDefinitions>
                                                    <TextBlock x:Name="FontHeaderText" Grid.Column="0" Text="FONT STYLE (Segoe UI)" FontSize="9.5" FontWeight="Bold" Foreground="#9A9AB0" VerticalAlignment="Center"/>
                                                    <Button x:Name="BrowseFontBtn" Grid.Column="1" Style="{StaticResource PillBtn}" Content="+ All PC Fonts..." Padding="7,2" Margin="0"/>
                                                </Grid>
                                                <WrapPanel x:Name="FontPillPanel" Margin="0,0,0,0"/>
                                            </StackPanel>
                                        </Border>
                                    </StackPanel>

                                    <!-- TAB 2: LYRICS & FX (Lyrics Display, Subtitle Size, Word FX, Bass Beat Bounce) -->
                                    <StackPanel x:Name="PanelLyrics" Visibility="Collapsed">
                                        <!-- Lyrics Display & Subtitle Size Card -->
                                        <Border CornerRadius="12" Background="#12FFFFFF" BorderBrush="#1CFFFFFF" BorderThickness="1" Padding="11,8" Margin="0,0,0,8">
                                            <StackPanel>
                                                <TextBlock Text="LYRICS DISPLAY" FontSize="9.5" FontWeight="Bold" Foreground="#9A9AB0" Margin="0,0,0,5"/>
                                                <!-- 2-Line Lyrics Row -->
                                                <Grid x:Name="LyricsToggleRow" Background="Transparent" Cursor="Hand" Margin="0,3">
                                                    <Grid.ColumnDefinitions>
                                                        <ColumnDefinition Width="*"/>
                                                        <ColumnDefinition Width="Auto"/>
                                                    </Grid.ColumnDefinitions>
                                                    <StackPanel Grid.Column="0" VerticalAlignment="Center" Margin="0,0,10,0">
                                                        <TextBlock Text="2-Line Lyrics" FontSize="11" FontWeight="SemiBold" Foreground="#FFFFFF"/>
                                                        <TextBlock Text="Live synced lyrics directly under the player" FontSize="9" Foreground="#9696AC"/>
                                                    </StackPanel>
                                                    <Border x:Name="LyricsSwitchTrack" Grid.Column="1" Width="34" Height="18" CornerRadius="9" Background="#1DB954" VerticalAlignment="Center">
                                                        <Ellipse x:Name="LyricsSwitchKnob" Width="12" Height="12" Fill="#FFFFFF" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="3"/>
                                                    </Border>
                                                </Grid>

                                                <Border Height="1" Background="#14FFFFFF" Margin="0,5"/>

                                                <!-- Movie Subtitles Row -->
                                                <Grid x:Name="SubtitleModeRow" Background="Transparent" Cursor="Hand" Margin="0,3">
                                                    <Grid.ColumnDefinitions>
                                                        <ColumnDefinition Width="*"/>
                                                        <ColumnDefinition Width="Auto"/>
                                                    </Grid.ColumnDefinitions>
                                                    <StackPanel Grid.Column="0" VerticalAlignment="Center" Margin="0,0,10,0">
                                                        <TextBlock Text="Movie Subtitles Bar" FontSize="11" FontWeight="SemiBold" Foreground="#FFFFFF"/>
                                                        <TextBlock Text="Separate draggable cinema lyrics bar" FontSize="9" Foreground="#9696AC"/>
                                                    </StackPanel>
                                                    <Border x:Name="SubSwitchTrack" Grid.Column="1" Width="34" Height="18" CornerRadius="9" Background="#2EFFFFFF" VerticalAlignment="Center">
                                                        <Ellipse x:Name="SubSwitchKnob" Width="12" Height="12" Fill="#FFFFFF" HorizontalAlignment="Left" VerticalAlignment="Center" Margin="3"/>
                                                    </Border>
                                                </Grid>

                                                <TextBlock Text="SUBTITLE BAR SIZE" FontSize="9.5" FontWeight="Bold" Foreground="#9A9AB0" Margin="0,8,0,5"/>
                                                <Border CornerRadius="10" Background="#18000000" BorderBrush="#1EFFFFFF" BorderThickness="1" Padding="3">
                                                    <Grid>
                                                        <Grid.ColumnDefinitions>
                                                            <ColumnDefinition Width="*"/>
                                                            <ColumnDefinition Width="*"/>
                                                            <ColumnDefinition Width="*"/>
                                                            <ColumnDefinition Width="*"/>
                                                        </Grid.ColumnDefinitions>
                                                        <Button x:Name="SubSizeSmallBtn" Grid.Column="0" Style="{StaticResource SegmentBtn}" Content="Small" Padding="4,4"/>
                                                        <Button x:Name="SubSizeMedBtn" Grid.Column="1" Style="{StaticResource SegmentBtn}" Content="Medium" Padding="4,4"/>
                                                        <Button x:Name="SubSizeLargeBtn" Grid.Column="2" Style="{StaticResource SegmentBtn}" Content="Large" Padding="4,4"/>
                                                        <Button x:Name="SubSizeCinemaBtn" Grid.Column="3" Style="{StaticResource SegmentBtn}" Content="Cinema" Padding="4,4"/>
                                                    </Grid>
                                                </Border>
                                            </StackPanel>
                                        </Border>

                                        <!-- Word & Beat Effects Card -->
                                        <Border CornerRadius="12" Background="#12FFFFFF" BorderBrush="#1CFFFFFF" BorderThickness="1" Padding="11,9" Margin="0,0,0,2">
                                            <StackPanel>
                                                <TextBlock Text="WORD EFFECT STYLE" FontSize="9.5" FontWeight="Bold" Foreground="#9A9AB0" Margin="0,0,0,6"/>
                                                <Border CornerRadius="10" Background="#18000000" BorderBrush="#1EFFFFFF" BorderThickness="1" Padding="3">
                                                    <Grid>
                                                        <Grid.ColumnDefinitions>
                                                            <ColumnDefinition Width="*"/>
                                                            <ColumnDefinition Width="*"/>
                                                            <ColumnDefinition Width="*"/>
                                                        </Grid.ColumnDefinitions>
                                                        <Button x:Name="LyricWordFxBtn" Grid.Column="0" Style="{StaticResource SegmentBtn}" Content="Word FX" Padding="4,5"/>
                                                        <Button x:Name="LyricSpotBtn" Grid.Column="1" Style="{StaticResource SegmentBtn}" Content="Spotlight" Padding="4,5"/>
                                                        <Button x:Name="LyricClassicBtn" Grid.Column="2" Style="{StaticResource SegmentBtn}" Content="Classic" Padding="4,5"/>
                                                    </Grid>
                                                </Border>
                                                <TextBlock x:Name="LyricFxSubText" Text="Highlights each word as it's sung with themed effects on power words." FontSize="9" Foreground="#9A9AB2" Margin="2,5,0,8" TextWrapping="Wrap"/>

                                                <Border Height="1" Background="#18FFFFFF" Margin="0,0,0,7"/>

                                                <!-- Word Burst FX Toggle + Intensity -->
                                                <Grid x:Name="ScreenFxRow" Background="Transparent" Cursor="Hand" Margin="0,1">
                                                    <Grid.ColumnDefinitions>
                                                        <ColumnDefinition Width="*"/>
                                                        <ColumnDefinition Width="Auto"/>
                                                    </Grid.ColumnDefinitions>
                                                    <StackPanel Grid.Column="0" VerticalAlignment="Center" Margin="0,0,10,0">
                                                        <TextBlock Text="Word Burst FX" FontSize="11" FontWeight="SemiBold" Foreground="#FFFFFF"/>
                                                        <TextBlock Text="Hearts, embers, lightning, stars &amp; combos on key words" FontSize="9" Foreground="#9696AC"/>
                                                    </StackPanel>
                                                    <Border x:Name="ScreenFxSwitchTrack" Grid.Column="1" Width="34" Height="18" CornerRadius="9" Background="#1DB954" VerticalAlignment="Center">
                                                        <Ellipse x:Name="ScreenFxSwitchKnob" Width="12" Height="12" Fill="#FFFFFF" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="3"/>
                                                    </Border>
                                                </Grid>

                                                <TextBlock Text="FX INTENSITY" FontSize="9" FontWeight="Bold" Foreground="#9A9AB0" Margin="0,6,0,4"/>
                                                <Border CornerRadius="10" Background="#18000000" BorderBrush="#1EFFFFFF" BorderThickness="1" Padding="3" Margin="0,0,0,8">
                                                    <Grid>
                                                        <Grid.ColumnDefinitions>
                                                            <ColumnDefinition Width="*"/>
                                                            <ColumnDefinition Width="*"/>
                                                            <ColumnDefinition Width="*"/>
                                                            <ColumnDefinition Width="*"/>
                                                        </Grid.ColumnDefinitions>
                                                        <Button x:Name="FxIntLowBtn" Grid.Column="0" Style="{StaticResource SegmentBtn}" Content="Low" Padding="4,4"/>
                                                        <Button x:Name="FxIntMedBtn" Grid.Column="1" Style="{StaticResource SegmentBtn}" Content="Medium" Padding="4,4"/>
                                                        <Button x:Name="FxIntHighBtn" Grid.Column="2" Style="{StaticResource SegmentBtn}" Content="High" Padding="4,4"/>
                                                        <Button x:Name="FxIntMaxBtn" Grid.Column="3" Style="{StaticResource SegmentBtn}" Content="Max" Padding="4,4"/>
                                                    </Grid>
                                                </Border>

                                                <Border Height="1" Background="#14FFFFFF" Margin="0,0,0,7"/>

                                                <!-- Bass Beat Bounce Toggle + Scale Slider -->
                                                <Grid x:Name="DrumFxRow" Background="Transparent" Cursor="Hand" Margin="0,1">
                                                    <Grid.ColumnDefinitions>
                                                        <ColumnDefinition Width="*"/>
                                                        <ColumnDefinition Width="Auto"/>
                                                    </Grid.ColumnDefinitions>
                                                    <StackPanel Grid.Column="0" VerticalAlignment="Center" Margin="0,0,10,0">
                                                        <TextBlock Text="Bass Beat Bounce" FontSize="11" FontWeight="SemiBold" Foreground="#FFFFFF"/>
                                                        <TextBlock Text="Elastic wave &amp; sparks bouncing inside subtitles on drops" FontSize="9" Foreground="#9696AC"/>
                                                    </StackPanel>
                                                    <Border x:Name="DrumFxSwitchTrack" Grid.Column="1" Width="34" Height="18" CornerRadius="9" Background="#1DB954" VerticalAlignment="Center">
                                                        <Ellipse x:Name="DrumFxSwitchKnob" Width="12" Height="12" Fill="#FFFFFF" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="3"/>
                                                    </Border>
                                                </Grid>

                                                <Grid Margin="2,6,2,1">
                                                    <Grid.ColumnDefinitions>
                                                        <ColumnDefinition Width="62"/>
                                                        <ColumnDefinition Width="*"/>
                                                        <ColumnDefinition Width="34"/>
                                                    </Grid.ColumnDefinitions>
                                                    <TextBlock Grid.Column="0" Text="BASS FX" FontSize="9.5" FontWeight="Bold" Foreground="#9A9AB0" VerticalAlignment="Center"/>
                                                    <Grid x:Name="BassScaleHitArea" Grid.Column="1" Height="16" Background="Transparent" Cursor="Hand" VerticalAlignment="Center">
                                                        <Border Height="4.5" CornerRadius="2.25" Background="#36FFFFFF" VerticalAlignment="Center"/>
                                                        <Border x:Name="BassScaleFill" Height="4.5" CornerRadius="2.25" Background="#1DB954" HorizontalAlignment="Left" VerticalAlignment="Center" Width="0"/>
                                                        <Ellipse x:Name="BassScaleDot" Width="10" Height="10" Fill="#FFFFFF" Stroke="#1DB954" StrokeThickness="1.8" HorizontalAlignment="Left" VerticalAlignment="Center" Margin="-5,0,0,0" IsHitTestVisible="False"/>
                                                    </Grid>
                                                    <TextBlock x:Name="BassScalePercentText" Grid.Column="2" Text="55%" FontSize="10.5" FontWeight="SemiBold" Foreground="#D4D4E2" HorizontalAlignment="Right" VerticalAlignment="Center"/>
                                                </Grid>

                                                <Border Height="1" Background="#14FFFFFF" Margin="0,7,0,7"/>

                                                <!-- Context-Aware Song Mood FX Toggle -->
                                                <Grid x:Name="ContextMoodRow" Background="Transparent" Cursor="Hand" Margin="0,1">
                                                    <Grid.ColumnDefinitions>
                                                        <ColumnDefinition Width="*"/>
                                                        <ColumnDefinition Width="Auto"/>
                                                    </Grid.ColumnDefinitions>
                                                    <StackPanel Grid.Column="0" VerticalAlignment="Center" Margin="0,0,10,0">
                                                        <TextBlock Text="Context-Aware Mood FX" FontSize="11" FontWeight="SemiBold" Foreground="#FFFFFF"/>
                                                        <TextBlock x:Name="ContextMoodSubText" Text="Adapts colors, speed &amp; bass to each song's vibe (Chill)" FontSize="9" Foreground="#9696AC"/>
                                                    </StackPanel>
                                                    <Border x:Name="ContextMoodSwitchTrack" Grid.Column="1" Width="34" Height="18" CornerRadius="9" Background="#1DB954" VerticalAlignment="Center">
                                                        <Ellipse x:Name="ContextMoodSwitchKnob" Width="12" Height="12" Fill="#FFFFFF" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="3"/>
                                                    </Border>
                                                </Grid>
                                            </StackPanel>
                                        </Border>
                                    </StackPanel>

                                    <!-- TAB 3: LAYOUT (Widget Size, Screen Position, Animation, Auto-Hide & Dynamic Island) -->
                                    <StackPanel x:Name="PanelLayout" Visibility="Collapsed">
                                        <!-- Size & Screen Position Card -->
                                        <Border CornerRadius="12" Background="#12FFFFFF" BorderBrush="#1CFFFFFF" BorderThickness="1" Padding="11,9" Margin="0,0,0,8">
                                            <StackPanel>
                                                <TextBlock Text="WIDGET SIZE" FontSize="9.5" FontWeight="Bold" Foreground="#9A9AB0" Margin="0,0,0,6"/>
                                                <WrapPanel x:Name="SizePillPanel" Margin="0,0,0,6"/>

                                                <Border Height="1" Background="#18FFFFFF" Margin="0,2,0,8"/>

                                                <TextBlock Text="SCREEN POSITION" FontSize="9.5" FontWeight="Bold" Foreground="#9A9AB0" Margin="0,0,0,6"/>
                                                <WrapPanel x:Name="CornerPillPanel" Margin="0,0,0,0"/>
                                            </StackPanel>
                                        </Border>

                                        <!-- Entrance Animation Card -->
                                        <Border CornerRadius="12" Background="#12FFFFFF" BorderBrush="#1CFFFFFF" BorderThickness="1" Padding="11,9" Margin="0,0,0,8">
                                            <StackPanel>
                                                <TextBlock Text="ENTRANCE ANIMATION" FontSize="9.5" FontWeight="Bold" Foreground="#9A9AB0" Margin="0,0,0,6"/>
                                                <WrapPanel x:Name="AnimPillPanel" Margin="0,0,0,0"/>
                                            </StackPanel>
                                        </Border>

                                        <!-- Auto-Hide & Dynamic Island Card -->
                                        <Border CornerRadius="12" Background="#12FFFFFF" BorderBrush="#1CFFFFFF" BorderThickness="1" Padding="11,9" Margin="0,0,0,2">
                                            <StackPanel>
                                                <Grid Margin="0,0,0,8">
                                                    <Grid.ColumnDefinitions>
                                                        <ColumnDefinition Width="Auto"/>
                                                        <ColumnDefinition Width="*"/>
                                                        <ColumnDefinition Width="Auto"/>
                                                    </Grid.ColumnDefinitions>
                                                    <StackPanel Grid.Column="0" VerticalAlignment="Center" Margin="0,0,10,0">
                                                        <TextBlock Text="AUTO-HIDE" FontSize="9.5" FontWeight="Bold" Foreground="#9A9AB0"/>
                                                        <TextBlock Text="Seconds visible" FontSize="9" Foreground="#7A7A90"/>
                                                    </StackPanel>
                                                    <Grid x:Name="HideDelayHitArea" Grid.Column="1" Height="16" Background="Transparent" Cursor="Hand" VerticalAlignment="Center">
                                                        <Border Height="4.5" CornerRadius="2.25" Background="#36FFFFFF" VerticalAlignment="Center"/>
                                                        <Border x:Name="HideDelayFill" Height="4.5" CornerRadius="2.25" Background="#1DB954" HorizontalAlignment="Left" VerticalAlignment="Center" Width="0"/>
                                                        <Ellipse x:Name="HideDelayDot" Width="10" Height="10" Fill="#FFFFFF" Stroke="#1DB954" StrokeThickness="1.8" HorizontalAlignment="Left" VerticalAlignment="Center" Margin="-5,0,0,0" IsHitTestVisible="False"/>
                                                    </Grid>
                                                    <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Center" Margin="8,0,0,0">
                                                        <TextBox x:Name="HideDelayBox" Style="{StaticResource RoundedInput}" Width="38" Height="23" Text="6" HorizontalContentAlignment="Center"/>
                                                        <TextBlock Text="s" FontSize="10.5" FontWeight="SemiBold" Foreground="#C4C4D0" VerticalAlignment="Center" Margin="4,0,0,0"/>
                                                    </StackPanel>
                                                </Grid>

                                                <Border Height="1" Background="#14FFFFFF" Margin="0,0,0,7"/>

                                                <!-- Dynamic Island Row -->
                                                <Grid x:Name="DynamicIslandRow" Background="Transparent" Cursor="Hand" Margin="0,1">
                                                    <Grid.ColumnDefinitions>
                                                        <ColumnDefinition Width="*"/>
                                                        <ColumnDefinition Width="Auto"/>
                                                    </Grid.ColumnDefinitions>
                                                    <StackPanel Grid.Column="0" VerticalAlignment="Center" Margin="0,0,10,0">
                                                        <TextBlock Text="Dynamic Island" FontSize="11" FontWeight="SemiBold" Foreground="#FFFFFF"/>
                                                        <TextBlock Text="Shrinks to a sleek top pill after hiding; blooms on hover" FontSize="9" Foreground="#9696AC"/>
                                                    </StackPanel>
                                                    <Border x:Name="IslandSwitchTrack" Grid.Column="1" Width="34" Height="18" CornerRadius="9" Background="#2EFFFFFF" VerticalAlignment="Center">
                                                        <Ellipse x:Name="IslandSwitchKnob" Width="12" Height="12" Fill="#FFFFFF" HorizontalAlignment="Left" VerticalAlignment="Center" Margin="3"/>
                                                    </Border>
                                                </Grid>
                                            </StackPanel>
                                        </Border>
                                    </StackPanel>

                                    <!-- TAB 4: GAMING (Gaming Mode, Mouse Click-Through & Spotify Account) -->
                                    <StackPanel x:Name="PanelFeatures" Visibility="Collapsed">
                                        <!-- Fancy Gaming Mode Banner Card -->
                                        <Border x:Name="GameModeCard" CornerRadius="12" BorderBrush="#881DB954" BorderThickness="1.2" Padding="11,9" Margin="0,0,0,8" Cursor="Hand">
                                            <Border.Background>
                                                <LinearGradientBrush StartPoint="0,0" EndPoint="1,0">
                                                    <GradientStop x:Name="GameGrad1" Color="#341DB954" Offset="0.0"/>
                                                    <GradientStop Color="#16161E2A" Offset="1.0"/>
                                                </LinearGradientBrush>
                                            </Border.Background>
                                            <Grid>
                                                <Grid.ColumnDefinitions>
                                                    <ColumnDefinition Width="Auto"/>
                                                    <ColumnDefinition Width="*"/>
                                                    <ColumnDefinition Width="Auto"/>
                                                </Grid.ColumnDefinitions>
                                                <Border x:Name="GameIconBadge" Grid.Column="0" Width="28" Height="28" CornerRadius="8" Background="#331DB954" Margin="0,0,10,0" VerticalAlignment="Center">
                                                    <Path x:Name="GameIconPath" Data="M7,2 L17,2 L13.5,9 L18,9 L9,22 L11,13 L6,13 Z" Fill="#1DB954" Stretch="Uniform" Width="13" Height="13" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                                                </Border>
                                                <StackPanel Grid.Column="1" VerticalAlignment="Center">
                                                    <TextBlock Text="Gaming Mode" FontSize="11.5" FontWeight="Bold" Foreground="#FFFFFF"/>
                                                    <TextBlock x:Name="GameModeSubText" Text="Active • Low-GPU • Zero Focus Steal" FontSize="9.5" Foreground="#B4B4C6"/>
                                                </StackPanel>
                                                <Border x:Name="GameSwitchTrack" Grid.Column="2" Width="36" Height="20" CornerRadius="10" Background="#1DB954" VerticalAlignment="Center">
                                                    <Ellipse x:Name="GameSwitchKnob" Width="14" Height="14" Fill="#FFFFFF" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="3"/>
                                                </Border>
                                            </Grid>
                                        </Border>

                                        <!-- Keep Smooth FX In-Game Card -->
                                        <Border x:Name="SmoothInGameCard" CornerRadius="12" Background="#12FFFFFF" BorderBrush="#1CFFFFFF" BorderThickness="1" Padding="11,8" Margin="0,0,0,8" Cursor="Hand">
                                            <Grid>
                                                <Grid.ColumnDefinitions>
                                                    <ColumnDefinition Width="*"/>
                                                    <ColumnDefinition Width="Auto"/>
                                                </Grid.ColumnDefinitions>
                                                <StackPanel Grid.Column="0" VerticalAlignment="Center" Margin="0,0,10,0">
                                                    <TextBlock Text="Keep Smooth FX In-Game" FontSize="11" FontWeight="SemiBold" Foreground="#FFFFFF"/>
                                                    <TextBlock x:Name="SmoothInGameSubText" Text="Full 60 FPS lyrics &amp; FX while gaming" FontSize="9" Foreground="#9696AC"/>
                                                </StackPanel>
                                                <Border x:Name="SmoothInGameSwitchTrack" Grid.Column="1" Width="34" Height="18" CornerRadius="9" Background="#1DB954" VerticalAlignment="Center">
                                                    <Ellipse x:Name="SmoothInGameSwitchKnob" Width="12" Height="12" Fill="#FFFFFF" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="3"/>
                                                </Border>
                                            </Grid>
                                        </Border>

                                        <!-- Resource / CPU Priority 3-Way Selector Card -->
                                        <Border x:Name="ResourcePrioCard" CornerRadius="12" Background="#12FFFFFF" BorderBrush="#1CFFFFFF" BorderThickness="1" Padding="11,9" Margin="0,0,0,8">
                                            <StackPanel>
                                                <Grid Margin="0,0,0,7">
                                                    <Grid.ColumnDefinitions>
                                                        <ColumnDefinition Width="*"/>
                                                        <ColumnDefinition Width="Auto"/>
                                                    </Grid.ColumnDefinitions>
                                                    <TextBlock Grid.Column="0" Text="RESOURCE PRIORITY" FontSize="9.5" FontWeight="Bold" Foreground="#9A9AB0" VerticalAlignment="Center"/>
                                                    <TextBlock x:Name="ResourcePrioBadge" Grid.Column="1" Text="NORMAL" FontSize="9.5" FontWeight="Bold" Foreground="#1DB954" VerticalAlignment="Center"/>
                                                </Grid>
                                                <Border CornerRadius="10" Background="#18000000" BorderBrush="#1EFFFFFF" BorderThickness="1" Padding="3">
                                                    <Grid>
                                                        <Grid.ColumnDefinitions>
                                                            <ColumnDefinition Width="*"/>
                                                            <ColumnDefinition Width="*"/>
                                                            <ColumnDefinition Width="*"/>
                                                        </Grid.ColumnDefinitions>
                                                        <Button x:Name="PrioEcoBtn" Grid.Column="0" Style="{StaticResource SegmentBtn}" Content="Eco" Padding="6,5"/>
                                                        <Button x:Name="PrioNormalBtn" Grid.Column="1" Style="{StaticResource SegmentBtn}" Content="Normal" Padding="6,5"/>
                                                        <Button x:Name="PrioHighBtn" Grid.Column="2" Style="{StaticResource SegmentBtn}" Content="High" Padding="6,5"/>
                                                    </Grid>
                                                </Border>
                                            </StackPanel>
                                        </Border>

                                        <!-- Click-Through 3-Way Segmented Control Card -->
                                        <Border x:Name="ClickModeCard" CornerRadius="12" Background="#12FFFFFF" BorderBrush="#1CFFFFFF" BorderThickness="1" Padding="11,9" Margin="0,0,0,8">
                                            <StackPanel>
                                                <Grid Margin="0,0,0,7">
                                                    <Grid.ColumnDefinitions>
                                                        <ColumnDefinition Width="*"/>
                                                        <ColumnDefinition Width="Auto"/>
                                                    </Grid.ColumnDefinitions>
                                                    <TextBlock Grid.Column="0" Text="MOUSE CLICK-THROUGH" FontSize="9.5" FontWeight="Bold" Foreground="#9A9AB0" VerticalAlignment="Center"/>
                                                    <TextBlock x:Name="ClickModeBadge" Grid.Column="1" Text="OFF" FontSize="9.5" FontWeight="Bold" Foreground="#1DB954" VerticalAlignment="Center"/>
                                                </Grid>
                                                <Border CornerRadius="10" Background="#18000000" BorderBrush="#1EFFFFFF" BorderThickness="1" Padding="3">
                                                    <Grid>
                                                        <Grid.ColumnDefinitions>
                                                            <ColumnDefinition Width="*"/>
                                                            <ColumnDefinition Width="*"/>
                                                            <ColumnDefinition Width="*"/>
                                                        </Grid.ColumnDefinitions>
                                                        <Button x:Name="ClickOffBtn" Grid.Column="0" Style="{StaticResource SegmentBtn}" Content="Off" Padding="6,5"/>
                                                        <Button x:Name="ClickAutoBtn" Grid.Column="1" Style="{StaticResource SegmentBtn}" Content="Auto (Games)" Padding="6,5"/>
                                                        <Button x:Name="ClickAlwaysBtn" Grid.Column="2" Style="{StaticResource SegmentBtn}" Content="Always" Padding="6,5"/>
                                                    </Grid>
                                                </Border>
                                                <TextBlock x:Name="ClickModeSubText" Text="Always clickable normally, even over games." FontSize="9.5" Foreground="#A0A0B6" Margin="2,6,0,0" TextWrapping="Wrap"/>
                                            </StackPanel>
                                        </Border>

                                        <!-- Compact Spotify Account Card -->
                                        <Border CornerRadius="12" Background="#12FFFFFF" BorderBrush="#1CFFFFFF" BorderThickness="1" Padding="11,8" Margin="0,0,0,2">
                                            <Grid>
                                                <Grid.ColumnDefinitions>
                                                    <ColumnDefinition Width="Auto"/>
                                                    <ColumnDefinition Width="*"/>
                                                    <ColumnDefinition Width="Auto"/>
                                                </Grid.ColumnDefinitions>
                                                <Ellipse x:Name="SpotifyStatusDot" Grid.Column="0" Width="8" Height="8" Fill="#1DB954" VerticalAlignment="Center" Margin="0,0,9,0"/>
                                                <StackPanel Grid.Column="1" VerticalAlignment="Center" Margin="0,0,8,0">
                                                    <TextBlock x:Name="SpotifyAccountTitle" Text="Spotify Volume &amp; Likes" FontSize="11" FontWeight="SemiBold" Foreground="#FFFFFF"/>
                                                    <TextBlock x:Name="SpotifyAccountSub" Text="In-app volume, Liked Songs, Shuffle &amp; Repeat" FontSize="9" Foreground="#9696AC"/>
                                                </StackPanel>
                                                <Button x:Name="SpotifyApiPill" Grid.Column="2" Style="{StaticResource PillBtn}" Content="Connect" Padding="10,4" Margin="0" VerticalAlignment="Center"/>
                                            </Grid>
                                        </Border>
                                    </StackPanel>
                                </Grid>
                            </ScrollViewer>
                        </StackPanel>
                    </Border>

                    <!-- Row 5: Lightweight GPU-composited Auto-Hide Countdown Bar (clipped cleanly by CardInnerGrid) -->
                    <Border x:Name="AutoHideBarContainer" Grid.Row="5" Height="3.5" Background="#1AFFFFFF">
                        <Border x:Name="AutoHideFill" Background="#1DB954" HorizontalAlignment="Stretch" RenderTransformOrigin="0,0.5">
                            <Border.RenderTransform>
                                <ScaleTransform x:Name="AutoHideScale" ScaleX="1"/>
                            </Border.RenderTransform>
                        </Border>
                    </Border>
                    </Grid>
                </Grid>
            </Border>
        </Border>
    </Grid>
</Window>
"@

$reader = New-Object System.Xml.XmlNodeReader $xaml
$window = [Windows.Markup.XamlReader]::Load($reader)

$animRoot           = $window.FindName('AnimRoot')
$outerFrameBorder   = $window.FindName('OuterFrameBorder')
$cardBorder         = $window.FindName('CardBorder')
$cardInnerGrid      = $window.FindName('CardInnerGrid')
$cardRimBrush       = $window.FindName('CardRimBrush')
$rimStop1           = $window.FindName('RimStop1')
$rimStop2           = $window.FindName('RimStop2')
$rimStop3           = $window.FindName('RimStop3')
$backdropClip       = $window.FindName('BackdropClip')
$backdropImage      = $window.FindName('BackdropImage')
$glassSheen         = $window.FindName('GlassSheen')
$cornerGlowStart    = $window.FindName('CornerGlowStart')
$cornerGlowEnd      = $window.FindName('CornerGlowEnd')
$cardScale          = $window.FindName('CardScale')
$cardTranslate      = $window.FindName('CardTranslate')
$artSlot            = $window.FindName('ArtSlot')
$artGlowHalo        = $window.FindName('ArtGlowHalo')
$artGlowScale       = $window.FindName('ArtGlowScale')
$artGlowStart       = $window.FindName('ArtGlowStart')
$artGlowEnd         = $window.FindName('ArtGlowEnd')
$artFrame           = $window.FindName('ArtFrame')
$artScale           = $window.FindName('ArtScale')
$artPlaceholder     = $window.FindName('ArtPlaceholder')
$mainArtBrush       = $window.FindName('MainArtBrush')
$eqBars             = @($window.FindName('EqBar1'), $window.FindName('EqBar2'), $window.FindName('EqBar3'), $window.FindName('EqBar4'), $window.FindName('EqBar5'), $window.FindName('EqBar6'), $window.FindName('EqBar7'))
$eqScales           = @($window.FindName('EqScale1'), $window.FindName('EqScale2'), $window.FindName('EqScale3'), $window.FindName('EqScale4'), $window.FindName('EqScale5'), $window.FindName('EqScale6'), $window.FindName('EqScale7'))
$quickActions       = $window.FindName('QuickActions')
$likeBtn            = $window.FindName('LikeBtn')
$heartOutline       = $window.FindName('HeartOutline')
$heartFilled        = $window.FindName('HeartFilled')
$shuffleBtn         = $window.FindName('ShuffleBtn')
$repeatBtn          = $window.FindName('RepeatBtn')
$repeatOneBadge     = $window.FindName('RepeatOneBadge')
$customizeBtn       = $window.FindName('CustomizeBtn')
$pinBtn             = $window.FindName('PinBtn')
$closeBtn           = $window.FindName('CloseBtn')
$trackInfoPanel     = $window.FindName('TrackInfoPanel')
$trackInfoTranslate = $window.FindName('TrackInfoTranslate')
$titleText          = $window.FindName('TitleText')
$artistText         = $window.FindName('ArtistText')
$prevBtn            = $window.FindName('PrevBtn')
$playPauseBtn       = $window.FindName('PlayPauseBtn')
$playGlyph          = $window.FindName('PlayGlyph')
$pauseGlyph         = $window.FindName('PauseGlyph')
$nextBtn            = $window.FindName('NextBtn')
$volumeContainer    = $window.FindName('VolumeContainer')
$muteBtn            = $window.FindName('MuteBtn')
$volOnGlyph         = $window.FindName('VolOnGlyph')
$volMuteGlyph       = $window.FindName('VolMuteGlyph')
$volumeHitArea      = $window.FindName('VolumeHitArea')
$volumeTrackBg      = $window.FindName('VolumeTrackBg')
$volumeFill         = $window.FindName('VolumeFill')
$volumeDot          = $window.FindName('VolumeDot')
$volumePercentText  = $window.FindName('VolumePercentText')
$elapsedTimeText    = $window.FindName('ElapsedTimeText')
$progressHitArea    = $window.FindName('ProgressHitArea')
$progressTrackBg    = $window.FindName('ProgressTrackBg')
$progressFill       = $window.FindName('ProgressFill')
$progGrad1          = $window.FindName('ProgGrad1')
$progGrad2          = $window.FindName('ProgGrad2')
$progressDot        = $window.FindName('ProgressDot')
$progressDotHalo    = $window.FindName('ProgressDotHalo')
$progressDotCore    = $window.FindName('ProgressDotCore')
$totalTimeText      = $window.FindName('TotalTimeText')
$lyricsSection      = $window.FindName('LyricsSection')
$lyricAccentBar     = $window.FindName('LyricAccentBar')
$lyricBarScale      = $window.FindName('LyricBarScale')
$lyricsTextPanel    = $window.FindName('LyricsTextPanel')
$lyricLine1Wrap     = $window.FindName('LyricLine1Wrap')
$lyricLine1Trans    = $window.FindName('LyricLine1Trans')
$lyricWordPanel     = $window.FindName('LyricWordPanel')
$lyricLine1         = $window.FindName('LyricLine1')
$lyricLine2         = $window.FindName('LyricLine2')
$lyricWordFxBtn     = $window.FindName('LyricWordFxBtn')
$lyricSpotBtn       = $window.FindName('LyricSpotBtn')
$lyricClassicBtn    = $window.FindName('LyricClassicBtn')
$lyricFxSubText     = $window.FindName('LyricFxSubText')
$screenFxRow        = $window.FindName('ScreenFxRow')
$screenFxSwitchTrack = $window.FindName('ScreenFxSwitchTrack')
$screenFxSwitchKnob  = $window.FindName('ScreenFxSwitchKnob')
$drumFxRow          = $window.FindName('DrumFxRow')
$drumFxSwitchTrack  = $window.FindName('DrumFxSwitchTrack')
$drumFxSwitchKnob   = $window.FindName('DrumFxSwitchKnob')
$contextMoodRow     = $window.FindName('ContextMoodRow')
$contextMoodSubText = $window.FindName('ContextMoodSubText')
$contextMoodSwitchTrack = $window.FindName('ContextMoodSwitchTrack')
$contextMoodSwitchKnob  = $window.FindName('ContextMoodSwitchKnob')
$bassScaleHitArea   = $window.FindName('BassScaleHitArea')
$bassScaleFill      = $window.FindName('BassScaleFill')
$bassScaleDot       = $window.FindName('BassScaleDot')
$bassScalePercentText = $window.FindName('BassScalePercentText')
$fxIntLowBtn        = $window.FindName('FxIntLowBtn')
$fxIntMedBtn        = $window.FindName('FxIntMedBtn')
$fxIntHighBtn       = $window.FindName('FxIntHighBtn')
$fxIntMaxBtn        = $window.FindName('FxIntMaxBtn')
$tabLookBtn         = $window.FindName('TabLookBtn')
$tabLyricsBtn       = $window.FindName('TabLyricsBtn')
$tabLayoutBtn       = $window.FindName('TabLayoutBtn')
$tabFeaturesBtn     = $window.FindName('TabFeaturesBtn')
$panelLook          = $window.FindName('PanelLook')
$panelLyrics        = $window.FindName('PanelLyrics')
$panelLayout        = $window.FindName('PanelLayout')
$panelFeatures      = $window.FindName('PanelFeatures')
$dynamicIslandRow   = $window.FindName('DynamicIslandRow')
$islandSwitchTrack  = $window.FindName('IslandSwitchTrack')
$islandSwitchKnob   = $window.FindName('IslandSwitchKnob')
$lyricsToggleRow    = $window.FindName('LyricsToggleRow')
$lyricsSwitchTrack  = $window.FindName('LyricsSwitchTrack')
$lyricsSwitchKnob   = $window.FindName('LyricsSwitchKnob')
$subtitleModeRow    = $window.FindName('SubtitleModeRow')
$subSwitchTrack     = $window.FindName('SubSwitchTrack')
$subSwitchKnob      = $window.FindName('SubSwitchKnob')
$clickModeCard      = $window.FindName('ClickModeCard')
$clickModeBadge     = $window.FindName('ClickModeBadge')
$clickModeSubText   = $window.FindName('ClickModeSubText')
$clickOffBtn        = $window.FindName('ClickOffBtn')
$clickAutoBtn       = $window.FindName('ClickAutoBtn')
$clickAlwaysBtn     = $window.FindName('ClickAlwaysBtn')
$gameModeCard       = $window.FindName('GameModeCard')
$smoothInGameCard   = $window.FindName('SmoothInGameCard')
$smoothInGameSubText = $window.FindName('SmoothInGameSubText')
$smoothInGameSwitchTrack = $window.FindName('SmoothInGameSwitchTrack')
$smoothInGameSwitchKnob  = $window.FindName('SmoothInGameSwitchKnob')
$resourcePrioBadge  = $window.FindName('ResourcePrioBadge')
$prioEcoBtn         = $window.FindName('PrioEcoBtn')
$prioNormalBtn      = $window.FindName('PrioNormalBtn')
$prioHighBtn        = $window.FindName('PrioHighBtn')
$gameGrad1          = $window.FindName('GameGrad1')
$gameIconBadge      = $window.FindName('GameIconBadge')
$gameIconPath       = $window.FindName('GameIconPath')
$gameModeSubText    = $window.FindName('GameModeSubText')
$gameSwitchTrack    = $window.FindName('GameSwitchTrack')
$gameSwitchKnob     = $window.FindName('GameSwitchKnob')
$spotifyStatusDot   = $window.FindName('SpotifyStatusDot')
$spotifyAccountTitle = $window.FindName('SpotifyAccountTitle')
$spotifyAccountSub  = $window.FindName('SpotifyAccountSub')
$spotifyApiPill     = $window.FindName('SpotifyApiPill')
$script:ActiveCustomizeTab = 'Look'
$opacityHitArea     = $window.FindName('OpacityHitArea')
$opacityFill        = $window.FindName('OpacityFill')
$opacityDot         = $window.FindName('OpacityDot')
$opacityPercentText = $window.FindName('OpacityPercentText')
$hideDelayHitArea   = $window.FindName('HideDelayHitArea')
$hideDelayFill      = $window.FindName('HideDelayFill')
$hideDelayDot       = $window.FindName('HideDelayDot')
$hideDelayBox       = $window.FindName('HideDelayBox')
$accentPickerBtn    = $window.FindName('AccentPickerBtn')
$accentHexBox       = $window.FindName('AccentHexBox')
$textPickerBtn      = $window.FindName('TextPickerBtn')
$textHexBox         = $window.FindName('TextHexBox')
$microPillView      = $window.FindName('MicroPillView')
$microArtBrush      = $window.FindName('MicroArtBrush')
$microBars          = @($window.FindName('MicroBar1'), $window.FindName('MicroBar2'), $window.FindName('MicroBar3'), $window.FindName('MicroBar4'), $window.FindName('MicroBar5'))
$microScales        = @($window.FindName('MicroScale1'), $window.FindName('MicroScale2'), $window.FindName('MicroScale3'), $window.FindName('MicroScale4'), $window.FindName('MicroScale5'))
$microPillText      = $window.FindName('MicroPillText')
$fullPlayerHeader   = $window.FindName('FullPlayerHeader')
$fullProgressRow    = $window.FindName('FullProgressRow')
$customizeDrawer    = $window.FindName('CustomizeDrawer')
$swatchPanel        = $window.FindName('SwatchPanel')
$textSwatchPanel    = $window.FindName('TextSwatchPanel')
$animPillPanel      = $window.FindName('AnimPillPanel')
$themePillPanel     = $window.FindName('ThemePillPanel')
$fontHeaderText     = $window.FindName('FontHeaderText')
$browseFontBtn      = $window.FindName('BrowseFontBtn')
$fontPillPanel      = $window.FindName('FontPillPanel')
$transparentSliderBox = $window.FindName('TransparentSliderBox')
$tintHitArea        = $window.FindName('TintHitArea')
$tintFill           = $window.FindName('TintFill')
$tintDot            = $window.FindName('TintDot')
$tintPercentText    = $window.FindName('TintPercentText')
$sizePillPanel      = $window.FindName('SizePillPanel')
$subSizeSmallBtn    = $window.FindName('SubSizeSmallBtn')
$subSizeMedBtn      = $window.FindName('SubSizeMedBtn')
$subSizeLargeBtn    = $window.FindName('SubSizeLargeBtn')
$subSizeCinemaBtn   = $window.FindName('SubSizeCinemaBtn')
$cornerPillPanel    = $window.FindName('CornerPillPanel')
$autoHideBarContainer = $window.FindName('AutoHideBarContainer')
$autoHideFill       = $window.FindName('AutoHideFill')
$autoHideScale      = $window.FindName('AutoHideScale')

# Runtime state
$script:IsHovering        = $false
$script:IsCustomizing     = $false
$script:IsMicroMode       = $false
$script:HasCustomPos      = $false
$script:IsCardShown       = $false
$script:LastTrackKey      = ''
$script:LastArtworkKey    = ''
$script:WasPlaying        = $false
$script:EqRunning         = $false
$script:AutoHideMs        = $script:Settings.AutoHideSeconds * 1000
$script:HideTimer         = New-Object System.Windows.Threading.DispatcherTimer
$script:LastAutoClickState = $false
$script:SmartHudTickCount  = 0

$script:SwatchButtons     = @{}
$script:TextSwatchButtons = @{}
$script:AnimPillButtons   = @{}
$script:ThemePillButtons  = @{}
$script:FontPillButtons   = @{}
$script:SizePillButtons   = @{}
$script:CornerPillButtons = @{}
$script:TrayAnimItems     = @{}

# Standalone Floating Movie-Subtitle Lyrics Window
[xml]$subXaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Spotify Lyrics Subtitles"
        Width="780"
        SizeToContent="Height"
        WindowStyle="None"
        AllowsTransparency="True"
        Background="Transparent"
        Topmost="True"
        ShowInTaskbar="False"
        ShowActivated="False"
        WindowStartupLocation="Manual"
        ResizeMode="NoResize"
        FontFamily="Segoe UI"
        TextOptions.TextFormattingMode="Display"
        TextOptions.TextRenderingMode="ClearType"
        UseLayoutRounding="True">
    <Grid x:Name="SubRoot" Margin="10" HorizontalAlignment="Center">
        <Border x:Name="SubBackdrop" CornerRadius="16" Background="#B408080D" BorderBrush="#2CFFFFFF" BorderThickness="1.2" Cursor="SizeAll" ToolTip="Drag to reposition subtitles" RenderTransformOrigin="0.5,0.5">
            <Border.RenderTransform>
                <ScaleTransform x:Name="SubBackdropScale" ScaleX="1" ScaleY="1"/>
            </Border.RenderTransform>
            <Grid x:Name="SubInnerGrid">
                <!-- Inner Beat-Drop Glow & Spark Canvas (clipped pixel-perfectly inside the rounded subtitle box!) -->
                <Canvas IsHitTestVisible="False">
                    <Border x:Name="SubBeatFlash"
                            Width="{Binding ActualWidth, ElementName=SubContentPad}"
                            Height="{Binding ActualHeight, ElementName=SubContentPad}"
                            Opacity="0" IsHitTestVisible="False"/>
                    <Canvas x:Name="SubFxCanvas"
                            Width="{Binding ActualWidth, ElementName=SubContentPad}"
                            Height="{Binding ActualHeight, ElementName=SubContentPad}"
                            IsHitTestVisible="False"/>
                </Canvas>
                <Border x:Name="SubContentPad" Padding="24,11,24,12">
                    <StackPanel x:Name="SubTextStack" HorizontalAlignment="Center">
                        <Grid x:Name="SubLine1Wrap" HorizontalAlignment="Center" RenderTransformOrigin="0.5,0.5">
                            <Grid.RenderTransform>
                                <TranslateTransform x:Name="SubLine1Trans" X="0" Y="0"/>
                            </Grid.RenderTransform>
                            <WrapPanel x:Name="SubWordPanel" Orientation="Horizontal" HorizontalAlignment="Center" MaxWidth="720" Visibility="Collapsed"/>
                            <TextBlock x:Name="SubLine1" Text="" FontSize="22" FontWeight="Bold" Foreground="#FFFFFF" TextAlignment="Center" TextWrapping="Wrap" MaxWidth="720"/>
                        </Grid>
                        <!-- Sleek Live Sung-Progress Glow Line -->
                        <Border x:Name="SubLyricBarTrack" Width="180" Height="2.5" CornerRadius="1.25" Background="#22FFFFFF" HorizontalAlignment="Center" Margin="0,6,0,2">
                            <Border x:Name="SubLyricGlowBar" Height="2.5" CornerRadius="1.25" Background="#1DB954" HorizontalAlignment="Stretch" RenderTransformOrigin="0,0.5">
                                <Border.RenderTransform>
                                    <ScaleTransform x:Name="SubLyricGlowScale" ScaleX="0.05" ScaleY="1"/>
                                </Border.RenderTransform>
                            </Border>
                        </Border>
                        <TextBlock x:Name="SubLine2" Text="" FontSize="14.5" FontWeight="SemiBold" Foreground="#B8FFFFFF" TextAlignment="Center" TextWrapping="Wrap" MaxWidth="700" Margin="0,3,0,0"/>
                    </StackPanel>
                </Border>
            </Grid>
        </Border>
    </Grid>
</Window>
"@

$subtitleWindow    = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $subXaml))
$subBackdrop       = $subtitleWindow.FindName('SubBackdrop')
$subBackdropScale  = $subtitleWindow.FindName('SubBackdropScale')
$subInnerGrid      = $subtitleWindow.FindName('SubInnerGrid')
$subBeatFlash      = $subtitleWindow.FindName('SubBeatFlash')
$subFxCanvas       = $subtitleWindow.FindName('SubFxCanvas')
$subContentPad     = $subtitleWindow.FindName('SubContentPad')
$subTextStack      = $subtitleWindow.FindName('SubTextStack')

function Update-SubClip {
    $w = $subInnerGrid.ActualWidth; $h = $subInnerGrid.ActualHeight
    if ($w -gt 0 -and $h -gt 0) {
        $clip = New-Object System.Windows.Media.RectangleGeometry([System.Windows.Rect]::new(0, 0, $w, $h), 15.0, 15.0)
        $clip.Freeze()
        $subInnerGrid.Clip = $clip
    }
}
$subInnerGrid.Add_SizeChanged({ Update-SubClip })

$script:SubFxClearTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:SubFxClearTimer.Interval = [TimeSpan]::FromMilliseconds(650)
$script:SubFxClearTimer.Add_Tick({
    $script:SubFxClearTimer.Stop()
    $subFxCanvas.Children.Clear()
    $subBackdrop.BorderBrush = New-HexBrush '#FFFFFF' 44
})
$subLine1Wrap      = $subtitleWindow.FindName('SubLine1Wrap')
$subLine1Trans     = $subtitleWindow.FindName('SubLine1Trans')
$subWordPanel      = $subtitleWindow.FindName('SubWordPanel')
$subLine1          = $subtitleWindow.FindName('SubLine1')
$subLyricBarTrack  = $subtitleWindow.FindName('SubLyricBarTrack')
$subLyricGlowBar   = $subtitleWindow.FindName('SubLyricGlowBar')
$subLyricGlowScale = $subtitleWindow.FindName('SubLyricGlowScale')
$subLine2          = $subtitleWindow.FindName('SubLine2')

# Pre-cached Power-Word FX Gradient Brushes (zero per-frame allocations)
function New-GradBrush([string]$Hex1, [string]$Hex2) {
    $g = New-Object System.Windows.Media.LinearGradientBrush
    $g.StartPoint = [System.Windows.Point]::new(0, 0); $g.EndPoint = [System.Windows.Point]::new(1, 1)
    $g.GradientStops.Add((New-Object System.Windows.Media.GradientStop((Convert-HexToColor $Hex1 255), 0.0)))
    $g.GradientStops.Add((New-Object System.Windows.Media.GradientStop((Convert-HexToColor $Hex2 255), 1.0)))
    $g.Freeze()
    return $g
}

$script:PowerWordBrushes = @{
    Fire     = New-GradBrush '#FF4D00' '#FFD166'
    Electric = New-GradBrush '#38BDF8' '#FDE047'
    Love     = New-GradBrush '#FF3D8B' '#FFB3C6'
    Ice      = New-GradBrush '#38BDF8' '#BAE6FD'
    Star     = New-GradBrush '#FDE047' '#FFFBEB'
    Dark     = New-GradBrush '#F43F5E' '#A855F7'
    Hype     = New-GradBrush '#4ADE80' '#22D3EE'
    Money    = New-GradBrush '#10B981' '#FDE047'
    Cosmic   = New-GradBrush '#818CF8' '#EC4899'
    Time     = New-GradBrush '#E2E8F0' '#F59E0B'
    Wind     = New-GradBrush '#E0F2FE' '#6EE7B7'
    Toxic    = New-GradBrush '#A3E635' '#D946EF'
    Nature   = New-GradBrush '#34D399' '#F472B6'
    Royal    = New-GradBrush '#A855F7' '#FACC15'
    Sound    = New-GradBrush '#F472B6' '#38BDF8'
    Desire   = New-GradBrush '#FB7185' '#FDBA74'
    Urgent   = New-GradBrush '#FFFFFF' '#FACC15'
    Heartache = New-GradBrush '#93C5FD' '#A5B4FC'
    Joy      = New-GradBrush '#FDE047' '#6EE7B7'
    Ocean    = New-GradBrush '#00D4FF' '#38BDF8'
    Blade    = New-GradBrush '#F8FAFC' '#94A3B8'
    Smoke    = New-GradBrush '#E2E8F0' '#9CA3AF'
    Explicit = New-GradBrush '#FF1744' '#FF9100'
}
$script:PowerWordHex = @{
    Fire = '#FF6B00'; Electric = '#38BDF8'; Love = '#FF4D8D'; Ice = '#38BDF8'
    Star = '#FDE047'; Dark = '#F43F5E'; Hype = '#4ADE80'
    Money = '#10B981'; Cosmic = '#818CF8'; Time = '#F59E0B'
    Wind = '#7DD3FC'; Toxic = '#A3E635'; Nature = '#34D399'
    Royal = '#C084FC'; Sound = '#F472B6'
    Desire = '#FB7185'; Urgent = '#FACC15'; Heartache = '#93C5FD'; Joy = '#6EE7B7'; Ocean = '#00D4FF'; Blade = '#E2E8F0'; Smoke = '#CBD5E1'; Explicit = '#FF1744'
}

# Ultra-fast O(1) Power-Word Dictionary (500+ root words -> 1,500+ matched forms with stem lookup)
$script:PowerWordMap = @{}
$script:PowerWordCatalog = @{
    Fire     = 'fire flame burn burnt hot heat blaze lit ignite inferno hellfire sunburn wildfire scorch ember lava melt fever explode explosion dynamite gasoline torch flare spark volcano phoenix bonfire campfire matchstick cinder roast sizzle boiling boil ignite fiery burning flames embers sparks'
    Electric = 'lightning thunder thunderbolt electric electricity shock shockwave flash storm energy power boom bang voltage static strike zap blast laser strobe pulse surge wire supercharged volt amp watt circuit sparkler neon blitz jolt charge charged overload current plasma'
    Love     = 'love lover heart heartbeat kiss baby babe soul angel sweet darling honey crush romance romantic adore hug embrace passion desire cupid gorgeous beautiful tender blush marry marriage wedding valentine sweetheart soulmate beloved cherish affection cuddle devotion forevermore cutie lovely'
    Ice      = 'rain cry cried tear tears blue ice icy cold freeze frozen snow winter chill frost hurricane shiver glacier pour blizzard hail sleet iceberg arctic polar crystal wet drip drop tearful weeping weep sob'
    Ocean    = 'sea ocean wave waves water tide tides tidal sail sailing ship boat pirate pirates shore shoreline beach surf surfing swim swimming dive diving deep depth depths river lake stream flood tsunami current currents anchor harbor island coast bay lagoon coral splash ripple ripples drift drifting drown drowning sink sinking float floating submerge liquid aqua marine seaweed voyage captain crew compass salty surfboard waterfall fountain puddle undertow whirlpool reef overboard deck hull mast cannon kraken mermaid siren seashell'
    Blade    = 'sword swords blade blades knife knives dagger daggers katana saber cutlass scythe axe spear lance arrow arrows slash slashing slice slicing cut cutting stab stabbing pierce piercing sharp razor steel iron metal armor shield knight samurai ninja warrior duel cleave carve edge edged sheath shrapnel bullet bullets trigger gun guns shot shots sniper reload weapon weapons claw claws'
    Star     = 'star shine glow light gold golden diamond sun sunshine moon moonlight dream heaven magic miracle bright sparkle glitter halo sunrise sunset comet aurora radiant shimmer gleam glimmer beam prism crystal dazzling dazzle luminous lantern twilight starlight stardust glowstick gleam'
    Dark     = 'dark darkness night shadow ghost dead die death blood bleed pain broken break fall demon hell void rage scream fight war lost alone devil monster nightmare curse wicked scar chaos shatter fear haunt haunted grave skull vampire reaper abyss sinister doom gloom misery sorrow agony hollow bleed shadowland'
    Money    = 'money cash rich bank dollar million billion millionaire billionaire chain iced flex drip luxury gucci benz ferrari lamborghini lambo porsche rolex prada louis versace coupe vip boss paid racks bands stacks treasure fortune bling vault cheque check spend spending baller ballin wealth wealthy diamond emerald redstone pickaxe minecraft creeper obsidian mining'
    Cosmic   = 'space galaxy universe planet orbit rocket alien cosmos nebula meteor asteroid eclipse gravity infinity infinite beyond astral supernova constellation saturn mars venus jupiter mercury neptune portal dimension warp astronaut spaceship starship interstellar cosmic milkyway blackhole comet'
    Time     = 'time clock midnight second minute hour forever eternity wait rewind replay yesterday tomorrow memory memories nostalgia fade slow pause moment timeless hourglass tick tock decade century dawn dusk era future past stopwatch countdown endless eternal timeless'
    Wind     = 'wind breeze air breathe breath float drift wing fly soar whisper sky feather free freedom escape horizon glide sail kite tornado cyclone gust lift levitate airborne weightless atmosphere zephyr draft gusty floaty'
    Toxic    = 'toxic poison poisoned poisonous acid venom radioactive glitch glitchy virus cyber matrix digital chrome mutant slime potion elixir brew mix mixed mixing remix concoction serum antidote overdose dose drug drugs pill pills perc lean sip sipping cup doublecup purple syrup trippy trip trippin hallucinate dizzy spin spinning drunk wasted faded buzzed psycho insane twisted static error hack hacked hacker corrupted corrupt venomize biohazard meltdown nuclear chemical chemistry formula lab distort distorted warp warped chaos chaotic infect infected infection contagious plague sting bite fangs serpent snake cobra viper'
    Smoke    = 'smoke smokes smoking smoky puff puffs puffing cloud clouds cloudy fog foggy mist misty haze hazy vapor vape steam steaming fume fumes exhale inhale blunt blunts joint joints cigar cigarette cigarettes ash ashes ashtray smog billow wisp wisps smolder incense hookah bong kush weed maryjane dank chronic chimney'
    Explicit = 'fuck fucks fucked fucking fuckin fucker fuckers motherfucker motherfuckers motherfucking shit shits shitty bullshit bitch bitches bitching bastard bastards cunt cunts dick dicks cock cocks pussy ass asshole assholes damn dammit goddamn piss pissed wank wanker wankers balls whore slut hoe hoes twat bollocks prick jackass dumbass badass wtf stfu fml nigga niggas'
    Nature   = 'flower rose bloom garden forest woods tree leaf leaves spring summer autumn petal earth world jungle meadow rainbow butterfly butterflies paradise island palm beach mountain valley canyon desert wildflower cherry blossom lotus vine clover sunset sunrise riverlake'
    Hype     = 'dance party jump beat bass drop loud wild crazy fast run speed go yeah woo hey bounce vibe move turn rock roll rave club hype rush turbo overdrive unstoppable roar clap cheer festival confetti champagne toast cheers lit turnup crank pump'
    Royal    = 'king queen crown throne empire kingdom castle legend legendary champion victory win winner glory fame famous icon idol superstar goat trophy medal palace royal prince princess god goddess immortal undefeated conquer reign rule ruler dynasty majesty'
    Sound    = 'music song melody rhythm chorus symphony guitar piano drum violin radio stereo speaker echo sing sang voice shout volume sound audio remix vinyl record track tune harmony tempo acoustic concert stage spotlight encore mic microphone lyric lyrics'
    Desire   = 'want wanna need gotta crave wish touch feel felt close closer pull hold lips eyes skin body hands tonight obsessed addicted stay come please beg tempt temptation magnetic attract attraction draw drawn chase catch reach'
    Urgent   = 'now right hurry quick instant stop never always today here ready wake look listen watch focus truth swear promise enough done over finally last first only everything nothing real matter believe trust call text say tell know'
    Heartache = 'leave left gone away miss sorry hurt sad lonely empty lie lies lied fake cheat betray goodbye bye forget forgot forgotten regret apart distance silence quiet wrong mistake blame tired sick numb heavy forgive save rescue'
    Joy      = 'happy smile laugh fun good great amazing awesome wonderful perfect best better joy bliss alive life yes yay celebrate grateful blessed lucky proud sunny warm chill fine okay alright peace calm safe home hope pray'
}
foreach ($cat in $script:PowerWordCatalog.Keys) {
    foreach ($w in ($script:PowerWordCatalog[$cat] -split '\s+')) {
        if ($w -and -not $script:PowerWordMap.ContainsKey($w)) { $script:PowerWordMap[$w] = $cat }
    }
}

# Multi-word Phrase FX Dictionary (takes priority over single words so "need you", "want him", "broken heart", "on fire" trigger the exact vibe!)
$script:PowerPhraseMap = @{}
$script:PowerPhraseCatalog = @{
    Love      = @('need you','want you','miss you','love you','loved you','loving you','adore you','kiss you','kiss me','hold me','hold you','hug me','with you','for you','be mine','all mine','youre mine','make you mine','call you mine','still mine','heart is mine','my heart','your heart','my love','your love','my baby','true love','first love','in love','fall in love','crazy for you','die for you','stay with me','marry me','only you','want him','need him','want her','need her','miss him','miss her','love him','love her','close to you','next to you','think of you','dream of you')
    Fire      = @('on fire','set fire','catch fire','burn down','burn it','burn up','too hot','so hot','in flames','blow up','light it up','watch it burn','play with fire')
    Dark      = @('in the dark','all alone','fade to black','bleed out','go to hell','lose my mind','out of my mind','lost my mind','cold world')
    Ice       = @('in the rain','cold as ice','freezing cold','freeze time','tears fall','deep blue','ice cold')
    Star      = @('shooting star','touch the sky','light up','shine bright','into the sky','under the stars','like a diamond')
    Cosmic    = @('to the moon','out of space','zero gravity','outer space','another galaxy','black hole','so high','get high')
    Hype      = @('turn up','turn it up','hands up','lets go','drop the bass','feel the beat','all night','dance floor','get loud','go crazy','go wild','party all night','so fly')
    Urgent    = @('right now','right here','come back','dont stop','wake up','look at me','listen up','never again','one more time','need it now','want it now')
    Heartache = @('heart attack','heart attacks','heart stop','heart stopped','heart stops','broken heart','break my heart','broke my heart','breaking my heart','break your heart','broke your heart','heart is broken','heart was broken','heartache','heart ache','heartbreak','heart break','bleeding heart','cold heart','stone heart','black heart','dead heart','heavy heart','lonely heart','empty heart','torn heart','shattered heart','aching heart','sick heart','no heart','lost my heart','rip my heart','tear my heart','hurt my heart','dont leave','walk away','run away','let go','let you go','say goodbye','too late','miss me','forget me','never mind','give up','gave up','feeling blue','so blue','cold shoulder')
    Money     = @('big bank','cash out','get paid','make it rain','top floor','first class','high roller','mine diamonds','go mine','gonna mine','mining away','dig down')
    Ocean     = @('at sea','deep sea','open sea','high tide','low tide','tidal wave','ocean floor','sail away','make waves','sea of thieves','under water','underwater','into the sea','across the sea','lost at sea','by the sea','seven seas','on the water','in the water','the ocean','the sea','big wave','blue water')
    Toxic     = @('love potion','bad trip','acid rain','double cup','mix it up','slow motion','system error','toxic love','poison ivy','sweet poison','sip lean','purple rain')
    Blade     = @('draw my sword','cross swords','sharp edge','knife edge','double edged','cut deep','cut through','cold steel','pull the trigger','silver blade','razor sharp','cut me','stab me','sharp blade')
    Smoke     = @('puff puff','puff smoke','blow smoke','smoke cloud','cloud nine','in the clouds','up in smoke','smoke screen','secondhand smoke','thick smoke','pass the blunt','light one up','smoke it','blowing smoke','puffing smoke','smoke rings')
    Explicit  = @('fuck you','fuck off','fuck it','fuck up','fuck that','fuck this','fuck em','fuck all','no fucks','holy shit','oh shit','this shit','my shit','talking shit','talk shit','bull shit','son of a bitch','kiss my ass','kick ass','bad ass','in the balls')
}
foreach ($cat in $script:PowerPhraseCatalog.Keys) {
    foreach ($ph in $script:PowerPhraseCatalog[$cat]) {
        if (-not $script:PowerPhraseMap.ContainsKey($ph)) { $script:PowerPhraseMap[$ph] = $cat }
    }
}

function Get-PowerWordEffect([string]$RawWord) {
    $clean = ($RawWord -replace '[^a-zA-Z]', '').ToLowerInvariant()
    if (-not $clean) { return $null }
    if ($script:PowerWordMap.ContainsKey($clean)) { return $script:PowerWordMap[$clean] }
    if ($clean.Length -gt 4) {
        foreach ($suf in @('ing', 'ed', 'es', 's', 'er', 'ly')) {
            if ($clean.EndsWith($suf)) {
                $stem = $clean.Substring(0, $clean.Length - $suf.Length)
                if ($stem.Length -ge 3) {
                    if ($script:PowerWordMap.ContainsKey($stem)) { return $script:PowerWordMap[$stem] }
                    if ($script:PowerWordMap.ContainsKey($stem + 'e')) { return $script:PowerWordMap[$stem + 'e'] }
                }
            }
        }
    }
    return $null
}

$script:CurrentLyricStartSec = 0.0
$script:CurrentLyricEndSec   = 4.0
$script:CurrentLyricIsReal   = $false
$script:CurrentWordItems     = @()
$script:LastActiveWordIdx    = -1

# Fullscreen 100% Click-Through Ambient Word-FX Overlay (0% GPU when idle, never steals focus)
[xml]$fxXaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Spotify Word Screen FX"
        WindowStyle="None"
        AllowsTransparency="True"
        Background="Transparent"
        Topmost="True"
        ShowInTaskbar="False"
        ShowActivated="False"
        IsHitTestVisible="False"
        Focusable="False"
        WindowStartupLocation="Manual"
        ResizeMode="NoResize">
    <Grid x:Name="FxRoot" IsHitTestVisible="False">
        <Border x:Name="FxEdgeGlow" Opacity="0" IsHitTestVisible="False"/>
        <Canvas x:Name="FxCanvas" IsHitTestVisible="False"/>
    </Grid>
</Window>
"@

$fxWindow   = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $fxXaml))
$fxEdgeGlow = $fxWindow.FindName('FxEdgeGlow')
$fxCanvas   = $fxWindow.FindName('FxCanvas')
$script:FxRng = New-Object System.Random
$script:LastScreenFxUtc = [DateTimeOffset]::MinValue
$script:FxHideTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:FxHideTimer.Interval = [TimeSpan]::FromMilliseconds(1150)
$script:FxHideTimer.Add_Tick({
    $script:FxHideTimer.Stop()
    $fxCanvas.Children.Clear()
    $fxEdgeGlow.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null)
    $fxEdgeGlow.Opacity = 0
    if ($fxWindow.IsVisible) { $fxWindow.Hide() }
})

# Pre-frozen geometries & brushes for zero-allocation 60fps Word-FX bursts
$script:FxHeartGeo = [System.Windows.Media.Geometry]::Parse('M12,21.35 L10.55,20.03 C5.4,15.36 2,12.28 2,8.5 C2,5.42 4.42,3 7.5,3 C9.24,3 10.91,3.81 12,5.09 C13.09,3.81 14.76,3 16.5,3 C19.58,3 22,5.42 22,8.5 C22,12.28 18.6,15.36 13.45,20.04 L12,21.35 Z')
$script:FxHeartGeo.Freeze()
# 2-piece Cracked / Broken Heart (left & right halves split cleanly along a jagged crack!)
$script:FxBrokenHeartLeftGeo = [System.Windows.Media.Geometry]::Parse('M11.6,21.1 L10.55,20.03 C5.4,15.36 2,12.28 2,8.5 C2,5.42 4.42,3 7.5,3 C9.24,3 10.75,3.85 11.75,5.15 L10.2,9.2 L12.4,12.4 L10.1,16.2 Z')
$script:FxBrokenHeartLeftGeo.Freeze()
$script:FxBrokenHeartRightGeo = [System.Windows.Media.Geometry]::Parse('M12.4,21.1 L13.45,20.04 C18.6,15.36 22,12.28 22,8.5 C22,5.42 19.58,3 16.5,3 C14.76,3 13.25,3.85 12.25,5.15 L10.9,9.2 L13.1,12.4 L10.8,16.2 Z')
$script:FxBrokenHeartRightGeo.Freeze()
$script:FxStarGeo  = [System.Windows.Media.Geometry]::Parse('M12,0 L14.8,9.2 L24,12 L14.8,14.8 L12,24 L9.2,14.8 L0,12 L9.2,9.2 Z')
$script:FxStarGeo.Freeze()
$script:FxDiamondGeo = [System.Windows.Media.Geometry]::Parse('M12,1 L22,12 L12,23 L2,12 Z')
$script:FxDiamondGeo.Freeze()
$script:FxPetalGeo   = [System.Windows.Media.Geometry]::Parse('M12,2 C18,6 20,14 12,22 C4,14 6,6 12,2 Z')
$script:FxPetalGeo.Freeze()
# Classic bold curling/cresting ocean wave silhouette (6 deep curling hooks across 600px, seamless parallax!)
$script:FxWaveGeo      = [System.Windows.Media.Geometry]::Parse('M 0,44 C 24,44 40,12 64,2 C 50,12 48,28 66,33 C 78,36 88,28 100,44 C 124,44 140,12 164,2 C 150,12 148,28 166,33 C 178,36 188,28 200,44 C 224,44 240,12 264,2 C 250,12 248,28 266,33 C 278,36 288,28 300,44 C 324,44 340,12 364,2 C 350,12 348,28 366,33 C 378,36 388,28 400,44 C 424,44 440,12 464,2 C 450,12 448,28 466,33 C 478,36 488,28 500,44 C 524,44 540,12 564,2 C 550,12 548,28 566,33 C 578,36 588,28 600,44 L 600,62 L 0,62 Z')
$script:FxWaveGeo.Freeze()
$script:FxWaveCrestGeo = [System.Windows.Media.Geometry]::Parse('M 0,44 C 24,44 40,12 64,2 C 50,12 48,28 66,33 C 78,36 88,28 100,44 C 124,44 140,12 164,2 C 150,12 148,28 166,33 C 178,36 188,28 200,44 C 224,44 240,12 264,2 C 250,12 248,28 266,33 C 278,36 288,28 300,44 C 324,44 340,12 364,2 C 350,12 348,28 366,33 C 378,36 388,28 400,44 C 424,44 440,12 464,2 C 450,12 448,28 466,33 C 478,36 488,28 500,44 C 524,44 540,12 564,2 C 550,12 548,28 566,33 C 578,36 588,28 600,44')
$script:FxWaveCrestGeo.Freeze()
# Jagged punk/comic impact burst star & shock-hexagon for rotating Explicit / Swear Word combos
$script:FxBurstGeo     = [System.Windows.Media.Geometry]::Parse('M 50,0 L 62,32 L 96,14 L 74,44 L 100,62 L 66,64 L 76,98 L 48,74 L 20,96 L 34,62 L 0,56 L 30,40 L 12,10 L 42,30 Z')
$script:FxBurstGeo.Freeze()
$script:FxHexGeo       = [System.Windows.Media.Geometry]::Parse('M 50,2 L 92,26 L 92,74 L 50,98 L 8,74 L 8,26 Z')
$script:FxHexGeo.Freeze()
$script:FxSpikeGeo     = [System.Windows.Media.Geometry]::Parse('M 0,14 L 44,0 L 34,12 L 88,14 L 34,18 L 44,28 Z')
$script:FxSpikeGeo.Freeze()
$script:WaveFadeMask   = New-Object System.Windows.Media.LinearGradientBrush
$script:WaveFadeMask.StartPoint = [System.Windows.Point]::new(0, 0.5); $script:WaveFadeMask.EndPoint = [System.Windows.Point]::new(1, 0.5)
$script:WaveFadeMask.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.Color]::FromArgb(0,255,255,255), 0.0)))
$script:WaveFadeMask.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.Color]::FromArgb(255,255,255,255), 0.14)))
$script:WaveFadeMask.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.Color]::FromArgb(255,255,255,255), 0.86)))
$script:WaveFadeMask.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.Color]::FromArgb(0,255,255,255), 1.0)))
$script:WaveFadeMask.Freeze()
# Tapered crescent sword-slash geometry for Blade/Sword diagonal slash FX
$script:FxSlashGeo   = [System.Windows.Media.Geometry]::Parse('M 0,92 Q 110,18 240,0 Q 125,38 14,104 Z')
$script:FxSlashGeo.Freeze()
$script:FxBrushes = @{
    Fire1   = New-HexBrush '#FF5A00' 240; Fire2   = New-HexBrush '#FFD166' 245
    Elec1   = New-HexBrush '#38BDF8' 185; Elec2   = New-HexBrush '#FFFDF0' 255
    Love1   = New-HexBrush '#FF4D8D' 235; Love2   = New-HexBrush '#FFB3C6' 235
    Ice1    = New-HexBrush '#BAE6FD' 230; Ice2    = New-HexBrush '#38BDF8' 220
    Star1   = New-HexBrush '#FDE047' 245; Star2   = New-HexBrush '#FFFBEB' 250
    Dark1   = New-HexBrush '#F43F5E' 210; Dark2   = New-HexBrush '#A855F7' 210
    Hype1   = New-HexBrush '#4ADE80' 235; Hype2   = New-HexBrush '#22D3EE' 225
    Money1  = New-HexBrush '#10B981' 240; Money2  = New-HexBrush '#FDE047' 245
    Cosmic1 = New-HexBrush '#818CF8' 230; Cosmic2 = New-HexBrush '#EC4899' 235
    Time1   = New-HexBrush '#E2E8F0' 225; Time2   = New-HexBrush '#F59E0B' 235
    Wind1   = New-HexBrush '#E0F2FE' 210; Wind2   = New-HexBrush '#6EE7B7' 210
    Toxic1  = New-HexBrush '#A3E635' 240; Toxic2  = New-HexBrush '#D946EF' 235
    Nature1 = New-HexBrush '#34D399' 230; Nature2 = New-HexBrush '#F472B6' 235
    Royal1  = New-HexBrush '#A855F7' 235; Royal2  = New-HexBrush '#FACC15' 245
    Sound1  = New-HexBrush '#F472B6' 230; Sound2  = New-HexBrush '#38BDF8' 230
    Desire1 = New-HexBrush '#FB7185' 235; Desire2 = New-HexBrush '#FDBA74' 235
    Urgent1 = New-HexBrush '#FFFFFF' 245; Urgent2 = New-HexBrush '#FACC15' 245
    Ache1   = New-HexBrush '#93C5FD' 220; Ache2   = New-HexBrush '#A5B4FC' 220
    Joy1    = New-HexBrush '#FDE047' 240; Joy2    = New-HexBrush '#6EE7B7' 240
    Ocean1  = New-HexBrush '#00D4FF' 230; Ocean2  = New-HexBrush '#0284C7' 210; Ocean3 = New-HexBrush '#E0F7FF' 235
    Blade1  = New-HexBrush '#FFFFFF' 250; Blade2  = New-HexBrush '#94A3B8' 220; Blade3 = New-HexBrush '#F43F5E' 215
    Exp1    = New-HexBrush '#FF1744' 245; Exp2    = New-HexBrush '#FF9100' 245; Exp3   = New-HexBrush '#FFF176' 250
}
foreach ($b in $script:FxBrushes.Values) { $b.Freeze() }
$script:FxWindowStyled = $false

# Compact 960x280 100% Click-Through Word-FX Canvas (18x fewer pixels than 3440x1440 = silky 60fps + bold & unmistakable!)
function Ensure-FxWindowReady([switch]$BottomFloor, [double]$OverrideW = 0.0, [double]$OverrideH = 0.0) {
    $wa = [System.Windows.SystemParameters]::WorkArea
    $fw = if ($OverrideW -gt 0) { $OverrideW } else { 960.0 }
    $fh = if ($OverrideH -gt 0) { $OverrideH } else { 280.0 }
    if ($BottomFloor) {
        $fxWindow.Width  = $fw
        $fxWindow.Height = $fh
        $fxWindow.Left   = $wa.Left + (($wa.Width - $fw) / 2.0)
        $fxWindow.Top    = $wa.Bottom - $fh - 4.0
    } else {
        if ($subtitleWindow.IsVisible) {
            $anchorW = if ($subtitleWindow.ActualWidth -gt 0) { $subtitleWindow.ActualWidth } else { 780.0 }
            $anchorH = if ($subtitleWindow.ActualHeight -gt 0) { $subtitleWindow.ActualHeight } else { 90.0 }
            $cx = $subtitleWindow.Left + ($anchorW / 2.0)
            # Shift slightly upward so rising hearts, embers, stars, and lightning burst cleanly above the subtitle bar!
            $cy = $subtitleWindow.Top  + ($anchorH * 0.25)
        } elseif ($window.IsVisible -and -not $script:IsMicroMode) {
            $anchorW = if ($window.ActualWidth -gt 0) { $window.ActualWidth } else { 434.0 }
            $anchorH = if ($window.ActualHeight -gt 0) { $window.ActualHeight } else { 150.0 }
            $cx = $window.Left + ($anchorW / 2.0)
            $cy = $window.Top  + ($anchorH / 2.0)
        } else {
            $cx = $wa.Left + ($wa.Width / 2.0)
            $cy = $wa.Bottom - ($fh / 2.0) - 4.0
        }
        $fxWindow.Width  = $fw
        $fxWindow.Height = $fh
        $fxWindow.Left   = [Math]::Max($wa.Left, [Math]::Min($wa.Right - $fw, $cx - ($fw / 2.0)))
        $fxWindow.Top    = [Math]::Max($wa.Top,  [Math]::Min($wa.Bottom - $fh, $cy - ($fh / 2.0)))
    }

    if (-not $fxWindow.IsVisible) { $fxWindow.Show() }
    $fxWindow.Topmost = $true
    $fhwnd = (New-Object System.Windows.Interop.WindowInteropHelper($fxWindow)).Handle
    if ($fhwnd -ne [IntPtr]::Zero) {
        if (-not $script:FxWindowStyled) {
            [Win32Overlay]::ApplyGamingWindowStyle($fhwnd, $true, $false)
            $script:FxWindowStyled = $true
        }
        [Win32Overlay]::ShowWindow($fhwnd, [Win32Overlay]::SW_SHOWNOACTIVATE) | Out-Null
        [Win32Overlay]::SetWindowPos($fhwnd, [Win32Overlay]::HWND_TOPMOST, 0, 0, 0, 0,
            ([Win32Overlay]::SWP_NOMOVE -bor [Win32Overlay]::SWP_NOSIZE -bor [Win32Overlay]::SWP_NOACTIVATE -bor [Win32Overlay]::SWP_SHOWWINDOW)) | Out-Null
    }
}

# Smart Song-Context / Mood FX Profiles (zero-lag local lyric vibe analyzer)
$script:SongMoodProfiles = @{
    Hype       = @{ Key = 'Hype';       Label = 'Hype / Energy';       TintHex = '#FF6B2B'; BassMult = 1.22; SpeedMult = 0.84; IntMult = 1.16 }
    Heartbreak = @{ Key = 'Heartbreak'; Label = 'Heartbreak / Moody';  TintHex = '#7AA7FF'; BassMult = 0.58; SpeedMult = 1.32; IntMult = 0.74 }
    Romantic   = @{ Key = 'Romantic';   Label = 'Romantic / Warm';     TintHex = '#FF7EB6'; BassMult = 0.78; SpeedMult = 1.15; IntMult = 0.90 }
    Dark       = @{ Key = 'Dark';       Label = 'Dark / Intense';      TintHex = '#B5179E'; BassMult = 1.14; SpeedMult = 1.05; IntMult = 1.08 }
    Cosmic     = @{ Key = 'Cosmic';     Label = 'Cosmic / Dreamy';     TintHex = '#56CFE1'; BassMult = 0.88; SpeedMult = 1.20; IntMult = 0.96 }
    Party      = @{ Key = 'Party';      Label = 'Party / Upbeat';      TintHex = '#FFD166'; BassMult = 1.12; SpeedMult = 0.90; IntMult = 1.10 }
    Chill      = @{ Key = 'Chill';      Label = 'Balanced / Chill';    TintHex = '';        BassMult = 1.00; SpeedMult = 1.00; IntMult = 1.00 }
}
$script:SongMood        = 'Chill'
$script:SongMoodProfile = $script:SongMoodProfiles['Chill']

$script:MoodKeywordSets = @{
    Hype       = @('fuck','fucking','shit','bitch','boom','bang','lit','rage','jump','loud','crazy','wild','fire','burn','war','fight','kill','shoot','gun','flex','drip','ice','money','cash','bands','boss','king','goat','savage','beast','turn','drop','bass','hard','fast','speed','run','bounce','go','yeah','uh','ayy','woah','let','go')
    Heartbreak = @('cry','crying','tears','tear','broken','break','broke','hurt','hurts','pain','alone','lonely','miss','missing','gone','leave','leaving','left','goodbye','sorry','regret','empty','cold','fade','fading','lost','lose','losing','heartbreak','cryin','bleed','scar','scars','memory','memories','without','never','apart','fall','falling','sad','ache','aching','drown','drowning','numb','suffer')
    Romantic   = @('love','loving','lover','kiss','kissing','hold','holding','touch','baby','darling','honey','sweet','heart','forever','always','yours','mine','together','angel','beautiful','pretty','eyes','smile','lips','stay','close','warm','heaven','adore','romance','dream','hug','desire','need','want','you')
    Dark       = @('dark','darkness','shadow','shadows','demon','demons','devil','hell','blood','bleed','dead','death','die','dying','grave','skull','bones','ghost','nightmare','evil','sin','curse','cursed','black','void','abyss','monster','witch','poison','venom','toxic','blade','knife','murder','fear','haunt','haunted','midnight','creep')
    Cosmic     = @('star','stars','moon','sun','sky','space','galaxy','universe','planet','orbit','cosmic','nebula','comet','dream','dreaming','dreams','float','floating','fly','flying','wings','clouds','heaven','light','lights','glow','shine','shining','horizon','infinity','eternity','astral','gravity','ethereal','wonder')
    Party      = @('party','dance','dancing','club','dj','night','tonight','drinks','drink','champagne','summer','sunshine','happy','smile','fun','celebrate','hands','up','vibe','vibes','groove','disco','pop','bottles','weekend','friends','good','time','feeling','alive','shine','bright','groove','move','shake')
}

function Get-ActiveSongMoodProfile {
    if ($script:Settings.ContextMoodFx -and $null -ne $script:SongMoodProfile) { return $script:SongMoodProfile }
    return $script:SongMoodProfiles['Chill']
}

function Analyze-SongContext($Lines, [string]$Title = '', [string]$Artist = '') {
    try {
        $sb = New-Object System.Text.StringBuilder
        if ($Title) { [void]$sb.Append($Title).Append(' ').Append($Title).Append(' ') }
        foreach ($ln in @($Lines)) {
            if ($ln -and $ln.Text) { [void]$sb.Append($ln.Text).Append(' ') }
        }
        $corpus = ($sb.ToString() -replace '[^a-zA-Z\s]', ' ').ToLowerInvariant()
        $tokens = @($corpus -split '\s+' | Where-Object { $_.Length -ge 2 })
        if ($tokens.Count -lt 4) {
            $script:SongMood = 'Chill'
            $script:SongMoodProfile = $script:SongMoodProfiles['Chill']
            Update-PillHighlights
            return
        }

        $scores = @{ Hype = 0.0; Heartbreak = 0.0; Romantic = 0.0; Dark = 0.0; Cosmic = 0.0; Party = 0.0 }
        $lookup = @{}
        foreach ($mKey in $script:MoodKeywordSets.Keys) {
            foreach ($kw in $script:MoodKeywordSets[$mKey]) {
                if (-not $lookup.ContainsKey($kw)) { $lookup[$kw] = New-Object System.Collections.Generic.List[string] }
                $lookup[$kw].Add($mKey)
            }
        }
        foreach ($tok in $tokens) {
            if ($lookup.ContainsKey($tok)) {
                foreach ($mKey in $lookup[$tok]) { $scores[$mKey] += 1.0 }
            }
        }
        # Normalize slightly so common Romantic words like 'you'/'want' don't drown out distinct moods
        $scores['Romantic'] *= 0.65
        $scores['Hype']     *= 0.90

        $bestMood = 'Chill'
        $bestVal  = 3.0  # Minimum signal threshold to leave neutral Chill
        foreach ($mKey in $scores.Keys) {
            if ($scores[$mKey] -gt $bestVal) {
                $bestVal  = $scores[$mKey]
                $bestMood = $mKey
            }
        }
        $script:SongMood = $bestMood
        $script:SongMoodProfile = $script:SongMoodProfiles[$bestMood]
        Update-PillHighlights
    } catch {
        $script:SongMood = 'Chill'
        $script:SongMoodProfile = $script:SongMoodProfiles['Chill']
    }
}

function Resolve-ContextualWordFx([string]$BaseFx, [string]$CleanWord, [string]$FullCleanLine) {
    if (-not $script:Settings.ContextMoodFx -or [string]::IsNullOrWhiteSpace($BaseFx)) { return $BaseFx }
    $mood = $script:SongMood

    # Line-level heartbreak / distress cues override romantic 'Love' words (e.g. "heart attack", "broken heart", "cold heart")
    $lineSad = ($FullCleanLine -match '\b(attack|attacks|broke|broken|break|breaking|cry|crying|tears|gone|leave|left|hurt|hurts|pain|lost|lose|losing|goodbye|without|alone|lonely|empty|never|bleed|bleeding|cold|stone|dead|die|dying|stop|stopped|stops|ache|aching|rip|tear|torn|shatter|shattered|crush|crushed|sick|heavy|flatline|scar|scars|numb|heartless)\b')
    $lineFlex = ($FullCleanLine -match '\b(chain|chains|wrist|watch|drip|diamond|diamonds|ring|gold|ice|money|cash|bands|flex|car|benz|rolex)\b')

    if ($CleanWord -in @('cold','freeze','frozen','chill','chillin','chilling','ice','icy')) {
        if ($mood -eq 'Heartbreak' -or $lineSad) { return 'Heartache' }
        if ($lineFlex -or $mood -eq 'Hype')     { return 'Money' }
        return 'Ice'
    }
    if ($CleanWord -in @('fire','burn','burning','flame','flames','heat','hot')) {
        if ($mood -eq 'Romantic')   { return 'Desire' }
        if ($mood -eq 'Heartbreak') { return 'Heartache' }
        return 'Fire'
    }
    if ($CleanWord -in @('night','nights','midnight','dark','darkness','shadow','shadows')) {
        if ($mood -eq 'Party')                    { return 'Sound' }
        if ($mood -in @('Cosmic','Romantic'))     { return 'Star' }
        return 'Dark'
    }
    if ($CleanWord -in @('heart','love','lover','baby','miss','missing')) {
        if ($mood -eq 'Heartbreak' -or $lineSad)  { return 'Heartache' }
        return 'Love'
    }
    if ($CleanWord -in @('high','fly','flying','sky','heaven','clouds','wings')) {
        if ($mood -in @('Hype','Party'))          { return 'Hype' }
        if ($mood -eq 'Heartbreak')               { return 'Heartache' }
        return 'Cosmic'
    }
    if ($CleanWord -in @('crazy','wild','insane','lose','lost','losing')) {
        if ($mood -eq 'Heartbreak' -or $lineSad)  { return 'Heartache' }
        if ($mood -eq 'Dark')                     { return 'Dark' }
        return 'Hype'
    }
    if ($CleanWord -eq 'mine') {
        if ($mood -eq 'Dark' -or $mood -eq 'Hype') { return 'Desire' }
    }
    return $BaseFx
}

function Get-FxIntensityConfig {
    switch ($script:Settings.FxIntensity) {
        'Low'  { return [pscustomobject]@{ CountMult = 0.70; SizeMult = 1.15; Opacity = 0.68; CooldownMs = 1800; WordMult = 0.80 } }
        'High' { return [pscustomobject]@{ CountMult = 1.45; SizeMult = 1.95; Opacity = 1.00; CooldownMs = 800;  WordMult = 1.35 } }
        'Max'  { return [pscustomobject]@{ CountMult = 1.85; SizeMult = 2.35; Opacity = 1.00; CooldownMs = 500;  WordMult = 1.55 } }
        default { return [pscustomobject]@{ CountMult = 1.10; SizeMult = 1.55; Opacity = 0.98; CooldownMs = 1150; WordMult = 1.15 } }
    }
}

$script:LastWordFxType  = ''
$script:WordFxCombo     = 1

function Test-ShouldThrottleInGame {
    return ($script:InFullscreenGame -and (-not $script:Settings.SmoothInGameFx -or $script:Settings.GameModeLowGpu))
}

function Apply-ProcessPriority {
    try {
        $mode = $script:Settings.ResourcePriority
        if ($script:Settings.GameModeLowGpu) { $mode = 'Eco' }
        $prio = switch ($mode) {
            'High'   { [System.Diagnostics.ProcessPriorityClass]::High }
            'Normal' { [System.Diagnostics.ProcessPriorityClass]::Normal }
            default  { [System.Diagnostics.ProcessPriorityClass]::BelowNormal }
        }
        [System.Diagnostics.Process]::GetCurrentProcess().PriorityClass = $prio
    } catch {}
}

function Set-ResourcePriority([string]$Level) {
    if ($Level -notin @('Eco', 'Normal', 'High')) { return }
    $script:Settings.ResourcePriority = $Level
    if ($Level -eq 'High' -and $script:Settings.GameModeLowGpu) {
        $script:Settings.GameModeLowGpu = $false
        if ($script:TrayGameModeItem) { $script:TrayGameModeItem.Checked = $false }
    }
    if ($Level -eq 'High') { $script:Settings.SmoothInGameFx = $true }
    Save-Settings
    Apply-ProcessPriority
    Update-BeatTimerCadence
    Update-PillHighlights
}

function Update-BeatTimerCadence {
    $throttle = Test-ShouldThrottleInGame
    $targetMs = if ($throttle) { 90 } elseif ($script:Settings.GameModeLowGpu) { 33 } elseif ($script:Settings.SmoothInGameFx) { 16 } else { 33 }
    $script:BeatTimer.Interval = [TimeSpan]::FromMilliseconds($targetMs)
}

function Trigger-ScreenWordFx([string]$FxType, [switch]$Force) {
    if ([string]::IsNullOrWhiteSpace($FxType)) { return }
    if (-not $script:Settings.ScreenWordFx -and -not $Force) { return }
    # Skip 3rd transparent layered FX window only when throttling in-game
    if ((Test-ShouldThrottleInGame) -and -not $Force) { return }
    $cfg = Get-FxIntensityConfig
    $now = [DateTimeOffset]::UtcNow
    $elapsedMs = ($now - $script:LastScreenFxUtc).TotalMilliseconds

    # Combo Escalation: repeated same-effect hits ("boom boom boom", "fire fire fire") bypass long cooldown & grow MUCH bigger!
    $isSameCombo = ($FxType -eq $script:LastWordFxType -and $elapsedMs -lt 3200)
    $minCd = if ($isSameCombo) { 240 } else { $cfg.CooldownMs }
    if (-not $Force -and ($elapsedMs -lt $minCd)) { return }
    $script:LastScreenFxUtc = $now

    if ($isSameCombo) {
        $script:WordFxCombo = [Math]::Min(5, $script:WordFxCombo + 1)
    } else {
        $script:WordFxCombo = 1
        $script:LastWordFxType = $FxType
    }
    $combo = $script:WordFxCombo
    $comboSizeBoost  = 1.0 + (($combo - 1) * 0.28)    # 1.0x -> 1.28x -> 1.56x -> 1.84x -> 2.12x!
    $comboCountBoost = 1.0 + (($combo - 1) * 0.35)    # 1.0x -> 1.35x -> 1.70x -> 2.05x -> 2.40x!

    if ($script:InFullscreenGame -and -not $Force) {
        Ensure-FxWindowReady -OverrideW 760.0 -OverrideH 200.0
    } else {
        Ensure-FxWindowReady
        # Expand stage smoothly on combos so "boom boom boom" bursts visibly bigger across the screen!
        if ($combo -gt 1) {
            $wa = [System.Windows.SystemParameters]::WorkArea
            $fw = [Math]::Min(1440.0, 960.0 + (($combo - 1) * 120.0))
            $fh = [Math]::Min(440.0,  280.0 + (($combo - 1) * 40.0))
            $cx = $fxWindow.Left + ($fxWindow.Width / 2.0)
            $cy = $fxWindow.Top  + ($fxWindow.Height / 2.0)
            $fxWindow.Width  = $fw; $fxWindow.Height = $fh
            $fxWindow.Left   = [Math]::Max($wa.Left, [Math]::Min($wa.Right - $fw, $cx - ($fw / 2.0)))
            $fxWindow.Top    = [Math]::Max($wa.Top,  [Math]::Min($wa.Bottom - $fh, $cy - ($fh / 2.0)))
        }
    }

    # On combo hits, stack new particles briefly instead of wiping the previous hit (capped at 45 for 60fps!)
    if (-not $isSameCombo -or $fxCanvas.Children.Count -gt 45) { $fxCanvas.Children.Clear() }
    $fxCanvas.Opacity = [Math]::Min(1.0, $cfg.Opacity * (1.0 + (($combo - 1) * 0.08)))
    $sw = $fxWindow.Width; $sh = $fxWindow.Height
    $mood = Get-ActiveSongMoodProfile
    $verseChorusMult = if ($script:Settings.ContextMoodFx) {
        if ($script:RollingPeak -lt 0.22) { 0.74 } elseif ($script:RollingPeak -gt 0.55) { 1.18 } else { 1.0 }
    } else { 1.0 }
    $gameCountCap = if ($script:InFullscreenGame -and -not $Force) { 0.55 } else { 1.0 }
    $cMult = [Math]::Min(3.2, $cfg.CountMult * $comboCountBoost * $mood.IntMult * $verseChorusMult * $gameCountCap)
    $sMult = [Math]::Min(2.3, $cfg.SizeMult  * $comboSizeBoost  * (0.85 + ($mood.IntMult * 0.15)))
    $cubicOut = New-Object System.Windows.Media.Animation.CubicEase
    $cubicOut.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseOut
    $cubicIn = New-Object System.Windows.Media.Animation.CubicEase
    $cubicIn.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseIn

    # Crisp localized neon aura bloom matching the Power-Word's color (brighter on combos, fades to 0 inside bounds!)
    $glowHex = if ($script:PowerWordHex.ContainsKey($FxType)) { $script:PowerWordHex[$FxType] } else { $script:ActiveAccentHex }
    $auraAlpha = [byte][Math]::Min(220, 130 + (($combo - 1) * 24))
    $aura = New-Object System.Windows.Media.RadialGradientBrush
    $aura.RadiusX = 0.44; $aura.RadiusY = 0.44
    $aura.GradientStops.Add((New-Object System.Windows.Media.GradientStop((Convert-HexToColor $glowHex $auraAlpha), 0.0)))
    $aura.GradientStops.Add((New-Object System.Windows.Media.GradientStop((Convert-HexToColor $glowHex ([byte][Math]::Min(120, 48 + (($combo - 1) * 16)))), 0.50)))
    $aura.GradientStops.Add((New-Object System.Windows.Media.GradientStop((Convert-HexToColor $glowHex 0), 1.0)))
    $aura.Freeze()
    $fxEdgeGlow.Background = $aura
    $auraStartOp = [Math]::Min(1.0, ($cfg.Opacity * 0.85) + (($combo - 1) * 0.06))
    $fxEdgeGlow.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim $auraStartOp 0.0 820 $cubicOut))

    switch ($FxType) {
        'Fire' {
            $cnt = [Math]::Max(4, [int][Math]::Round(9 * $cMult))
            for ($i = 0; $i -lt $cnt; $i++) {
                $sz = [Math]::Min(28.0, [Math]::Round($script:FxRng.Next(6, 12) * $sMult, 1))
                $el = New-Object System.Windows.Shapes.Ellipse
                $el.Width = $sz; $el.Height = $sz
                $el.Fill = if ($i % 2 -eq 0) { $script:FxBrushes['Fire1'] } else { $script:FxBrushes['Fire2'] }
                $x = $script:FxRng.Next(90, [int]($sw - 90))
                $y = $sh - $sz - 22
                [System.Windows.Controls.Canvas]::SetLeft($el, $x)
                [System.Windows.Controls.Canvas]::SetTop($el, $y)
                $tr = New-Object System.Windows.Media.TranslateTransform(0, 0)
                $el.RenderTransform = $tr
                $null = $fxCanvas.Children.Add($el)
                $maxRise = [Math]::Max(50, [int]($y - 28))
                $rise = -1.0 * $script:FxRng.Next([Math]::Min(65, $maxRise), $maxRise + 1)
                $drift = [double]$script:FxRng.Next(-38, 39)
                $dur = $script:FxRng.Next(520, 820)
                $tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 0.0 $rise $dur $cubicOut))
                $tr.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, (New-EaseAnim 0.0 $drift $dur $cubicOut))
                $el.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 0.95 0.0 $dur $cubicIn))
            }
        }
        'Electric' {
            $bolts = if ($cMult -ge 1.5) { @(0, 1, 2) } elseif ($cMult -lt 0.8) { @(0) } else { @(0, 1) }
            foreach ($side in $bolts) {
                $bx = if ($side -eq 0) { $script:FxRng.Next(80, 210) } elseif ($side -eq 1) { $script:FxRng.Next([int]($sw - 210), [int]($sw - 80)) } else { $script:FxRng.Next(260, [int]($sw - 260)) }
                $cy = 24.0
                $stepY = ($sh - 56.0) / 5.0
                $pts = New-Object System.Windows.Media.PointCollection
                $pts.Add([System.Windows.Point]::new($bx, $cy))
                for ($s = 0; $s -lt 5; $s++) {
                    $bx = [Math]::Max(36.0, [Math]::Min($sw - 36.0, $bx + $script:FxRng.Next(-32, 33)))
                    $cy = [Math]::Min($sh - 24.0, $cy + $stepY)
                    $pts.Add([System.Windows.Point]::new($bx, $cy))
                }
                $glowBolt = New-Object System.Windows.Shapes.Polyline
                $glowBolt.Points = $pts; $glowBolt.Stroke = $script:FxBrushes['Elec1']; $glowBolt.StrokeThickness = [Math]::Min(12.0, 5.5 * $sMult); $glowBolt.StrokeLineJoin = 'Round'
                $coreBolt = New-Object System.Windows.Shapes.Polyline
                $coreBolt.Points = $pts; $coreBolt.Stroke = $script:FxBrushes['Elec2']; $coreBolt.StrokeThickness = [Math]::Min(4.5, 2.2 * $sMult); $coreBolt.StrokeLineJoin = 'Round'
                $null = $fxCanvas.Children.Add($glowBolt); $null = $fxCanvas.Children.Add($coreBolt)
                $glowBolt.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 1.0 0.0 380 $cubicOut))
                $coreBolt.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 1.0 0.0 300 $cubicOut))
            }
        }
        'Love' {
            $cnt = [Math]::Max(3, [int][Math]::Round(6 * $cMult))
            for ($i = 0; $i -lt $cnt; $i++) {
                $p = New-Object System.Windows.Shapes.Path
                $p.Data = $script:FxHeartGeo; $p.Stretch = 'Uniform'; $sz = [Math]::Min(42.0, [Math]::Round($script:FxRng.Next(14, 22) * $sMult, 1)); $p.Width = $sz; $p.Height = $sz
                $p.Fill = if ($i % 2 -eq 0) { $script:FxBrushes['Love1'] } else { $script:FxBrushes['Love2'] }
                $x = $script:FxRng.Next(80, [int]($sw - 80 - $sz))
                $y = $script:FxRng.Next([int]($sh * 0.45), [int]($sh - $sz - 22))
                [System.Windows.Controls.Canvas]::SetLeft($p, $x); [System.Windows.Controls.Canvas]::SetTop($p, $y)
                $tr = New-Object System.Windows.Media.TranslateTransform(0, 0)
                $p.RenderTransform = $tr
                $null = $fxCanvas.Children.Add($p)
                $dur = $script:FxRng.Next(600, 880)
                $rise = -1.0 * [Math]::Min(105.0, [Math]::Max(40.0, $y - 26.0))
                $tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 0.0 $rise $dur $cubicOut))
                $p.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 0.94 0.0 $dur $cubicIn))
            }
        }
        'Ice' {
            $cnt = [Math]::Max(5, [int][Math]::Round(10 * $cMult))
            for ($i = 0; $i -lt $cnt; $i++) {
                $r = New-Object System.Windows.Controls.Border
                $rh = [Math]::Min(54.0, $script:FxRng.Next(18, 32) * $sMult)
                $r.Width = [Math]::Min(4.5, 2.2 * $sMult); $r.Height = $rh; $r.CornerRadius = [System.Windows.CornerRadius]::new(1.5)
                $r.Background = if ($i % 2 -eq 0) { $script:FxBrushes['Ice1'] } else { $script:FxBrushes['Ice2'] }
                $x = $script:FxRng.Next(70, [int]($sw - 70))
                [System.Windows.Controls.Canvas]::SetLeft($r, $x); [System.Windows.Controls.Canvas]::SetTop($r, 20)
                $tr = New-Object System.Windows.Media.TranslateTransform(0, 0)
                $r.RenderTransform = $tr
                $null = $fxCanvas.Children.Add($r)
                $dur = $script:FxRng.Next(480, 760)
                $fall = [Math]::Max(60.0, $sh - $rh - 42.0)
                $tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 0.0 $fall $dur $cubicIn))
                $r.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 0.90 0.0 $dur $cubicIn))
            }
        }
        'Star' {
            $cnt = [Math]::Max(4, [int][Math]::Round(8 * $cMult))
            for ($i = 0; $i -lt $cnt; $i++) {
                $p = New-Object System.Windows.Shapes.Path
                $p.Data = $script:FxStarGeo; $p.Stretch = 'Uniform'; $sz = [Math]::Min(40.0, [Math]::Round($script:FxRng.Next(13, 21) * $sMult, 1)); $p.Width = $sz; $p.Height = $sz
                $p.Fill = if ($i % 2 -eq 0) { $script:FxBrushes['Star1'] } else { $script:FxBrushes['Star2'] }
                $p.RenderTransformOrigin = [System.Windows.Point]::new(0.5, 0.5)
                $sc = New-Object System.Windows.Media.ScaleTransform(0.2, 0.2)
                $p.RenderTransform = $sc
                $x = $script:FxRng.Next(70, [int]($sw - 70 - $sz))
                $y = $script:FxRng.Next(36, [int]($sh - 36 - $sz))
                [System.Windows.Controls.Canvas]::SetLeft($p, $x); [System.Windows.Controls.Canvas]::SetTop($p, $y)
                $null = $fxCanvas.Children.Add($p)
                $dur = $script:FxRng.Next(540, 840)
                $sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 0.2 1.25 $dur $cubicOut))
                $sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 0.2 1.25 $dur $cubicOut))
                $p.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 1.0 0.0 $dur $cubicIn))
            }
        }
        'Dark' {
            # Dramatic crimson-violet twin shock rings collapsing/expanding around lyrics
            for ($i = 0; $i -lt 2; $i++) {
                $ring = New-Object System.Windows.Shapes.Ellipse
                $ring.Width = 110; $ring.Height = 110
                $ring.Stroke = if ($i -eq 0) { $script:FxBrushes['Dark1'] } else { $script:FxBrushes['Dark2'] }
                $ring.StrokeThickness = if ($i -eq 0) { 3.5 } else { 2.0 }
                $ring.RenderTransformOrigin = [System.Windows.Point]::new(0.5, 0.5)
                $sc = New-Object System.Windows.Media.ScaleTransform(1.8, 0.9)
                $ring.RenderTransform = $sc
                [System.Windows.Controls.Canvas]::SetLeft($ring, ($sw / 2.0) - 55)
                [System.Windows.Controls.Canvas]::SetTop($ring, ($sh / 2.0) - 55)
                $null = $fxCanvas.Children.Add($ring)
                $dur = if ($i -eq 0) { 560 } else { 700 }
                $sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 0.5 3.6 $dur $cubicOut))
                $sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 0.4 1.5 $dur $cubicOut))
                $ring.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 0.92 0.0 $dur $cubicOut))
            }
        }
        'Hype' {
            # Neon mint-cyan twin shockwave rings bursting outward from the lyrics
            for ($i = 0; $i -lt 2; $i++) {
                $ring = New-Object System.Windows.Shapes.Ellipse
                $ring.Width = 100; $ring.Height = 100
                $ring.Stroke = if ($i -eq 0) { $script:FxBrushes['Hype1'] } else { $script:FxBrushes['Hype2'] }
                $ring.StrokeThickness = if ($i -eq 0) { 3.5 } else { 2.2 }
                $ring.RenderTransformOrigin = [System.Windows.Point]::new(0.5, 0.5)
                $sc = New-Object System.Windows.Media.ScaleTransform(0.4, 0.4)
                $ring.RenderTransform = $sc
                [System.Windows.Controls.Canvas]::SetLeft($ring, ($sw / 2.0) - 50)
                [System.Windows.Controls.Canvas]::SetTop($ring, ($sh / 2.0) - 50)
                $null = $fxCanvas.Children.Add($ring)
                $dur = if ($i -eq 0) { 540 } else { 680 }
                $sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 0.4 3.8 $dur $cubicOut))
                $sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 0.4 1.6 $dur $cubicOut))
                $ring.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 0.92 0.0 $dur $cubicOut))
            }
        }
        'Money' {
            # Luxe emerald & gold floating diamonds glinting upward
            for ($i = 0; $i -lt 8; $i++) {
                $p = New-Object System.Windows.Shapes.Path
                $p.Data = $script:FxDiamondGeo; $p.Stretch = 'Uniform'; $sz = $script:FxRng.Next(11, 20); $p.Width = $sz; $p.Height = $sz
                $p.Fill = if ($i % 2 -eq 0) { $script:FxBrushes['Money1'] } else { $script:FxBrushes['Money2'] }
                $x = $script:FxRng.Next(60, [int]($sw - 70)); $y = $script:FxRng.Next(95, [int]($sh - 30))
                [System.Windows.Controls.Canvas]::SetLeft($p, $x); [System.Windows.Controls.Canvas]::SetTop($p, $y)
                $tr = New-Object System.Windows.Media.TranslateTransform(0, 0)
                $p.RenderTransform = $tr
                $null = $fxCanvas.Children.Add($p)
                $dur = $script:FxRng.Next(560, 860)
                $tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 0.0 -90.0 $dur $cubicOut))
                $p.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 0.96 0.0 $dur $cubicIn))
            }
        }
        'Cosmic' {
            # Nebula orbit ring + shooting-star streaks zipping diagonally
            $orbit = New-Object System.Windows.Shapes.Ellipse
            $orbit.Width = 140; $orbit.Height = 56; $orbit.Stroke = $script:FxBrushes['Cosmic1']; $orbit.StrokeThickness = 2.5
            $orbit.RenderTransformOrigin = [System.Windows.Point]::new(0.5, 0.5)
            $osc = New-Object System.Windows.Media.ScaleTransform(0.5, 0.5)
            $orbit.RenderTransform = $osc
            [System.Windows.Controls.Canvas]::SetLeft($orbit, ($sw / 2.0) - 70); [System.Windows.Controls.Canvas]::SetTop($orbit, ($sh / 2.0) - 28)
            $null = $fxCanvas.Children.Add($orbit)
            $osc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 0.5 3.4 720 $cubicOut))
            $osc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 0.5 2.4 720 $cubicOut))
            $orbit.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 0.90 0.0 720 $cubicOut))

            for ($i = 0; $i -lt 5; $i++) {
                $s = New-Object System.Windows.Controls.Border
                $s.Width = $script:FxRng.Next(28, 52); $s.Height = 2.5; $s.CornerRadius = [System.Windows.CornerRadius]::new(1.25)
                $s.Background = if ($i % 2 -eq 0) { $script:FxBrushes['Cosmic2'] } else { $script:FxBrushes['Star2'] }
                $x = $script:FxRng.Next(40, [int]($sw * 0.45)); $y = $script:FxRng.Next(18, [int]($sh - 60))
                [System.Windows.Controls.Canvas]::SetLeft($s, $x); [System.Windows.Controls.Canvas]::SetTop($s, $y)
                $tr = New-Object System.Windows.Media.TranslateTransform(0, 0)
                $s.RenderTransform = $tr
                $null = $fxCanvas.Children.Add($s)
                $dur = $script:FxRng.Next(440, 680)
                $tr.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, (New-EaseAnim 0.0 240.0 $dur $cubicOut))
                $tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 0.0 34.0 $dur $cubicOut))
                $s.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 0.95 0.0 $dur $cubicIn))
            }
        }
        'Time' {
            # Crisp silver-amber clockwork pulse ring + radial tick dashes
            $clk = New-Object System.Windows.Shapes.Ellipse
            $clk.Width = 96; $clk.Height = 96; $clk.Stroke = $script:FxBrushes['Time2']; $clk.StrokeThickness = 2.6
            $dc = New-Object System.Windows.Media.DoubleCollection; $dc.Add(3.0); $dc.Add(4.0)
            $clk.StrokeDashArray = $dc
            $clk.RenderTransformOrigin = [System.Windows.Point]::new(0.5, 0.5)
            $csc = New-Object System.Windows.Media.ScaleTransform(0.6, 0.6)
            $clk.RenderTransform = $csc
            [System.Windows.Controls.Canvas]::SetLeft($clk, ($sw / 2.0) - 48); [System.Windows.Controls.Canvas]::SetTop($clk, ($sh / 2.0) - 48)
            $null = $fxCanvas.Children.Add($clk)
            $csc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 0.6 2.8 700 $cubicOut))
            $csc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 0.6 1.9 700 $cubicOut))
            $clk.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 0.92 0.0 700 $cubicOut))
        }
        'Wind' {
            # Smooth horizontal wind ribbons gliding gracefully across the lyrics
            for ($i = 0; $i -lt 6; $i++) {
                $r = New-Object System.Windows.Controls.Border
                $r.Width = $script:FxRng.Next(55, 110); $r.Height = 2.2; $r.CornerRadius = [System.Windows.CornerRadius]::new(1.1)
                $r.Background = if ($i % 2 -eq 0) { $script:FxBrushes['Wind1'] } else { $script:FxBrushes['Wind2'] }
                $y = $script:FxRng.Next(24, [int]($sh - 34))
                [System.Windows.Controls.Canvas]::SetLeft($r, 20); [System.Windows.Controls.Canvas]::SetTop($r, $y)
                $tr = New-Object System.Windows.Media.TranslateTransform(0, 0)
                $r.RenderTransform = $tr
                $null = $fxCanvas.Children.Add($r)
                $dur = $script:FxRng.Next(520, 780)
                $tr.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, (New-EaseAnim 0.0 ($sw - 140) $dur $cubicOut))
                $r.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 0.85 0.0 $dur $cubicIn))
            }
        }
        'Toxic' {
            # Snappy acid-lime & magenta horizontal cyber glitch bars
            for ($i = 0; $i -lt 7; $i++) {
                $g = New-Object System.Windows.Controls.Border
                $g.Width = $script:FxRng.Next(45, 130); $g.Height = $script:FxRng.Next(3, 6)
                $g.Background = if ($i % 2 -eq 0) { $script:FxBrushes['Toxic1'] } else { $script:FxBrushes['Toxic2'] }
                $x = $script:FxRng.Next(60, [int]($sw - 160)); $y = $script:FxRng.Next(26, [int]($sh - 34))
                [System.Windows.Controls.Canvas]::SetLeft($g, $x); [System.Windows.Controls.Canvas]::SetTop($g, $y)
                $tr = New-Object System.Windows.Media.TranslateTransform(0, 0)
                $g.RenderTransform = $tr
                $null = $fxCanvas.Children.Add($g)
                $jolt = if ($i % 2 -eq 0) { 28.0 } else { -28.0 }
                $dur = $script:FxRng.Next(260, 440)
                $tr.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, (New-EaseAnim $jolt 0.0 $dur $cubicOut))
                $g.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 0.95 0.0 $dur $cubicOut))
            }
        }
        'Nature' {
            # Soft drifting emerald leaves & pink blossom petals
            for ($i = 0; $i -lt 8; $i++) {
                $p = New-Object System.Windows.Shapes.Path
                $p.Data = $script:FxPetalGeo; $p.Stretch = 'Uniform'; $sz = $script:FxRng.Next(11, 18); $p.Width = $sz; $p.Height = $sz
                $p.Fill = if ($i % 2 -eq 0) { $script:FxBrushes['Nature1'] } else { $script:FxBrushes['Nature2'] }
                $x = $script:FxRng.Next(50, [int]($sw - 80)); $y = $script:FxRng.Next(16, 75)
                [System.Windows.Controls.Canvas]::SetLeft($p, $x); [System.Windows.Controls.Canvas]::SetTop($p, $y)
                $tr = New-Object System.Windows.Media.TranslateTransform(0, 0)
                $p.RenderTransform = $tr
                $null = $fxCanvas.Children.Add($p)
                $dur = $script:FxRng.Next(620, 880)
                $tr.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, (New-EaseAnim 0.0 ([double]$script:FxRng.Next(35, 95)) $dur $cubicOut))
                $tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 0.0 ([double]$script:FxRng.Next(65, 125)) $dur $cubicOut))
                $p.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 0.92 0.0 $dur $cubicIn))
            }
        }
        'Royal' {
            # Regal purple & gold rising crown sparkles
            for ($i = 0; $i -lt 8; $i++) {
                $p = New-Object System.Windows.Shapes.Path
                $p.Data = if ($i % 2 -eq 0) { $script:FxStarGeo } else { $script:FxDiamondGeo }
                $p.Stretch = 'Uniform'; $sz = $script:FxRng.Next(12, 22); $p.Width = $sz; $p.Height = $sz
                $p.Fill = if ($i % 2 -eq 0) { $script:FxBrushes['Royal2'] } else { $script:FxBrushes['Royal1'] }
                $x = $script:FxRng.Next(60, [int]($sw - 70)); $y = $script:FxRng.Next(95, [int]($sh - 35))
                [System.Windows.Controls.Canvas]::SetLeft($p, $x); [System.Windows.Controls.Canvas]::SetTop($p, $y)
                $tr = New-Object System.Windows.Media.TranslateTransform(0, 0)
                $p.RenderTransform = $tr
                $null = $fxCanvas.Children.Add($p)
                $dur = $script:FxRng.Next(560, 840)
                $tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 0.0 -88.0 $dur $cubicOut))
                $p.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 0.96 0.0 $dur $cubicIn))
            }
        }
        'Sound' {
            # Dual neon magenta-cyan soundwave arcs pulsing outward
            for ($i = 0; $i -lt 2; $i++) {
                $ring = New-Object System.Windows.Shapes.Ellipse
                $ring.Width = 90; $ring.Height = 90
                $ring.Stroke = if ($i -eq 0) { $script:FxBrushes['Sound1'] } else { $script:FxBrushes['Sound2'] }
                $ring.StrokeThickness = if ($i -eq 0) { 3.0 } else { 2.0 }
                $ring.RenderTransformOrigin = [System.Windows.Point]::new(0.5, 0.5)
                $sc = New-Object System.Windows.Media.ScaleTransform(0.5, 0.5)
                $ring.RenderTransform = $sc
                [System.Windows.Controls.Canvas]::SetLeft($ring, ($sw / 2.0) - 45)
                [System.Windows.Controls.Canvas]::SetTop($ring, ($sh / 2.0) - 45)
                $null = $fxCanvas.Children.Add($ring)
                $dur = if ($i -eq 0) { 520 } else { 660 }
                $sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 0.5 4.0 $dur $cubicOut))
                $sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 0.5 1.5 $dur $cubicOut))
                $ring.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 0.90 0.0 $dur $cubicOut))
            }
        }
        'Desire' {
            # Warm coral-amber magnetic sparks drifting softly upward
            for ($i = 0; $i -lt 7; $i++) {
                $el = New-Object System.Windows.Shapes.Ellipse
                $sz = $script:FxRng.Next(5, 10); $el.Width = $sz; $el.Height = $sz
                $el.Fill = if ($i % 2 -eq 0) { $script:FxBrushes['Desire1'] } else { $script:FxBrushes['Desire2'] }
                $x = $script:FxRng.Next(70, [int]($sw - 70)); $y = $script:FxRng.Next(100, [int]($sh - 30))
                [System.Windows.Controls.Canvas]::SetLeft($el, $x); [System.Windows.Controls.Canvas]::SetTop($el, $y)
                $tr = New-Object System.Windows.Media.TranslateTransform(0, 0)
                $el.RenderTransform = $tr
                $null = $fxCanvas.Children.Add($el)
                $dur = $script:FxRng.Next(520, 780)
                $tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 0.0 -80.0 $dur $cubicOut))
                $el.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 0.92 0.0 $dur $cubicIn))
            }
        }
        'Urgent' {
            # Crisp golden-white emphatic flash bars snapping outward left & right
            for ($i = 0; $i -lt 4; $i++) {
                $bar = New-Object System.Windows.Controls.Border
                $bar.Width = $script:FxRng.Next(36, 72); $bar.Height = 2.5; $bar.CornerRadius = [System.Windows.CornerRadius]::new(1.25)
                $bar.Background = if ($i % 2 -eq 0) { $script:FxBrushes['Urgent1'] } else { $script:FxBrushes['Urgent2'] }
                $goRight = ($i % 2 -eq 0)
                $x = if ($goRight) { ($sw / 2.0) + 40 } else { ($sw / 2.0) - 110 }
                $y = $script:FxRng.Next(55, [int]($sh - 65))
                [System.Windows.Controls.Canvas]::SetLeft($bar, $x); [System.Windows.Controls.Canvas]::SetTop($bar, $y)
                $tr = New-Object System.Windows.Media.TranslateTransform(0, 0)
                $bar.RenderTransform = $tr
                $null = $fxCanvas.Children.Add($bar)
                $dx = if ($goRight) { 120.0 } else { -120.0 }
                $tr.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, (New-EaseAnim 0.0 $dx 360 $cubicOut))
                $bar.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 0.95 0.0 360 $cubicOut))
            }
        }
        'Heartache' {
            # Splitting cracked / broken hearts + soft periwinkle teardrops drifting downward
            $bhCnt = [Math]::Max(2, [int][Math]::Round(2 * $cMult))
            for ($i = 0; $i -lt $bhCnt; $i++) {
                $sz = [Math]::Min(34.0, [Math]::Round($script:FxRng.Next(18, 26) * $sMult, 1))
                $bx = $script:FxRng.Next(90, [int][Math]::Max(120, $sw - 90 - $sz))
                $by = $script:FxRng.Next(26, [int][Math]::Max(40, $sh * 0.42))
                $dur = $script:FxRng.Next(660, 920)
                foreach ($side in @(0, 1)) {
                    $hp = New-Object System.Windows.Shapes.Path
                    $hp.Data = if ($side -eq 0) { $script:FxBrokenHeartLeftGeo } else { $script:FxBrokenHeartRightGeo }
                    $hp.Stretch = 'Uniform'; $hp.Width = $sz; $hp.Height = $sz
                    $hp.Fill = if ($side -eq 0) { $script:FxBrushes['Ache1'] } else { $script:FxBrushes['Ache2'] }
                    [System.Windows.Controls.Canvas]::SetLeft($hp, $bx); [System.Windows.Controls.Canvas]::SetTop($hp, $by)
                    $tr = New-Object System.Windows.Media.TranslateTransform(0, 0)
                    $hp.RenderTransform = $tr
                    $null = $fxCanvas.Children.Add($hp)
                    $splitX = if ($side -eq 0) { -18.0 - ($sz * 0.35) } else { 18.0 + ($sz * 0.35) }
                    $dropY  = [Math]::Min($sh - $by - $sz - 12, 85.0 + ($sz * 0.8))
                    $tr.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, (New-EaseAnim 0.0 $splitX $dur $cubicOut))
                    $tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 0.0 $dropY $dur $cubicIn))
                    $hp.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 0.94 0.0 $dur $cubicIn))
                }
            }
            for ($i = 0; $i -lt 6; $i++) {
                $el = New-Object System.Windows.Shapes.Ellipse
                $sz = $script:FxRng.Next(4, 8); $el.Width = $sz; $el.Height = $sz + 3
                $el.Fill = if ($i % 2 -eq 0) { $script:FxBrushes['Ache1'] } else { $script:FxBrushes['Ache2'] }
                $x = $script:FxRng.Next(70, [int]($sw - 70)); $y = $script:FxRng.Next(24, 70)
                [System.Windows.Controls.Canvas]::SetLeft($el, $x); [System.Windows.Controls.Canvas]::SetTop($el, $y)
                $tr = New-Object System.Windows.Media.TranslateTransform(0, 0)
                $el.RenderTransform = $tr
                $null = $fxCanvas.Children.Add($el)
                $dur = $script:FxRng.Next(620, 880)
                $tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 0.0 105.0 $dur $cubicIn))
                $el.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 0.85 0.0 $dur $cubicIn))
            }
        }
        'Smoke' {
            # Soft billowing radial-gradient smoke cloud puffs expanding & drifting upward into thin air!
            $smokeGrad1 = New-Object System.Windows.Media.RadialGradientBrush
            $smokeGrad1.GradientStops.Add((New-Object System.Windows.Media.GradientStop((Convert-HexToColor '#E2E8F0' 155), 0.0)))
            $smokeGrad1.GradientStops.Add((New-Object System.Windows.Media.GradientStop((Convert-HexToColor '#94A3B8' 85), 0.50)))
            $smokeGrad1.GradientStops.Add((New-Object System.Windows.Media.GradientStop((Convert-HexToColor '#94A3B8' 0), 1.0)))
            $smokeGrad1.Freeze()
            $smokeGrad2 = New-Object System.Windows.Media.RadialGradientBrush
            $smokeGrad2.GradientStops.Add((New-Object System.Windows.Media.GradientStop((Convert-HexToColor '#CBD5E1' 145), 0.0)))
            $smokeGrad2.GradientStops.Add((New-Object System.Windows.Media.GradientStop((Convert-HexToColor '#A78BFA' 55), 0.55)))
            $smokeGrad2.GradientStops.Add((New-Object System.Windows.Media.GradientStop((Convert-HexToColor '#A78BFA' 0), 1.0)))
            $smokeGrad2.Freeze()

            $puffCnt = [Math]::Max(5, [int][Math]::Round(7 * $cMult))
            for ($i = 0; $i -lt $puffCnt; $i++) {
                $el = New-Object System.Windows.Shapes.Ellipse
                $sz = [Math]::Min(135.0, [Math]::Round($script:FxRng.Next(54, 92) * [Math]::Min(1.45, $sMult), 1))
                $el.Width = $sz; $el.Height = $sz * 0.78
                $el.Fill = if ($i % 3 -eq 0) { $smokeGrad2 } else { $smokeGrad1 }
                $el.RenderTransformOrigin = [System.Windows.Point]::new(0.5, 0.5)
                $grp = New-Object System.Windows.Media.TransformGroup
                $sc  = New-Object System.Windows.Media.ScaleTransform(0.45, 0.45)
                $tr  = New-Object System.Windows.Media.TranslateTransform(0.0, 0.0)
                $grp.Children.Add($sc); $grp.Children.Add($tr)
                $el.RenderTransform = $grp
                $x = $script:FxRng.Next(80, [int][Math]::Max(120, $sw - $sz - 80))
                $y = $script:FxRng.Next([int]($sh * 0.38), [int][Math]::Max(50, $sh - $el.Height - 16))
                [System.Windows.Controls.Canvas]::SetLeft($el, $x); [System.Windows.Controls.Canvas]::SetTop($el, $y)
                $null = $fxCanvas.Children.Add($el)
                $dur = $script:FxRng.Next(680, 960)
                $riseY  = -1.0 * [Math]::Min($y - 16, $script:FxRng.Next(45, 95))
                $driftX = [double]$script:FxRng.Next(-55, 56)
                $sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 0.45 1.75 $dur $cubicOut))
                $sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 0.45 1.65 $dur $cubicOut))
                $tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 0.0 $riseY $dur $cubicOut))
                $tr.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, (New-EaseAnim 0.0 $driftX $dur $cubicOut))
                $el.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 0.88 0.0 $dur $cubicIn))
            }
        }
        'Blade' {
            # Crisp diagonal samurai/sword slash arcs + metallic white-steel sparks flying off the cut!
            $slashes = if ($cMult -ge 1.35) { @(0, 1) } else { @(0) }
            foreach ($sIdx in $slashes) {
                $sp = New-Object System.Windows.Shapes.Path
                $sp.Data = $script:FxSlashGeo
                $sp.Stretch = 'Fill'
                $sp.Width  = [Math]::Min($sw - 180.0, 290.0 * [Math]::Min(1.5, $sMult))
                $sp.Height = [Math]::Min($sh - 60.0,  118.0 * [Math]::Min(1.4, $sMult))
                $sp.Fill   = if ($sIdx -eq 0) { $script:FxBrushes['Blade1'] } else { $script:FxBrushes['Blade2'] }
                $sp.Stroke = if ($sIdx -eq 0) { $script:FxBrushes['Blade3'] } else { $script:FxBrushes['Blade1'] }
                $sp.StrokeThickness = 1.6
                $sp.RenderTransformOrigin = [System.Windows.Point]::new(0.5, 0.5)
                $grp = New-Object System.Windows.Media.TransformGroup
                $sc  = New-Object System.Windows.Media.ScaleTransform(0.15, 0.15)
                $rot = New-Object System.Windows.Media.RotateTransform($(if ($sIdx -eq 0) { -12.0 } else { 158.0 }))
                $tr  = New-Object System.Windows.Media.TranslateTransform(0.0, 0.0)
                $grp.Children.Add($sc); $grp.Children.Add($rot); $grp.Children.Add($tr)
                $sp.RenderTransform = $grp
                $sx = ($sw / 2.0) - ($sp.Width / 2.0) + $(if ($sIdx -eq 0) { -20.0 } else { 20.0 })
                $sy = ($sh / 2.0) - ($sp.Height / 2.0)
                [System.Windows.Controls.Canvas]::SetLeft($sp, $sx)
                [System.Windows.Controls.Canvas]::SetTop($sp, $sy)
                $null = $fxCanvas.Children.Add($sp)
                $dur = 360 + ($sIdx * 60)
                $sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 0.15 1.25 180 $cubicOut))
                $sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 0.15 1.15 180 $cubicOut))
                $slideX = if ($sIdx -eq 0) { 45.0 } else { -45.0 }
                $tr.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, (New-EaseAnim (-$slideX) $slideX $dur $cubicOut))
                $sp.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 1.0 0.0 $dur $cubicOut))
            }
            # Metallic steel sparks bursting off the blade cut
            $spkCnt = [Math]::Max(5, [int][Math]::Round(7 * $cMult))
            for ($i = 0; $i -lt $spkCnt; $i++) {
                $el = New-Object System.Windows.Shapes.Path
                $el.Data = $script:FxDiamondGeo; $el.Stretch = 'Uniform'
                $sz = $script:FxRng.Next(6, 13); $el.Width = $sz; $el.Height = $sz
                $el.Fill = if ($i % 3 -eq 0) { $script:FxBrushes['Blade3'] } elseif ($i % 2 -eq 0) { $script:FxBrushes['Blade1'] } else { $script:FxBrushes['Blade2'] }
                $x = ($sw / 2.0) + $script:FxRng.Next(-110, 111)
                $y = ($sh / 2.0) + $script:FxRng.Next(-40, 41)
                [System.Windows.Controls.Canvas]::SetLeft($el, $x); [System.Windows.Controls.Canvas]::SetTop($el, $y)
                $tr = New-Object System.Windows.Media.TranslateTransform(0, 0)
                $el.RenderTransform = $tr
                $null = $fxCanvas.Children.Add($el)
                $dur = $script:FxRng.Next(320, 520)
                $tr.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, (New-EaseAnim 0.0 ([double]$script:FxRng.Next(-110, 111)) $dur $cubicOut))
                $tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 0.0 ([double]$script:FxRng.Next(-65, 66)) $dur $cubicOut))
                $el.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 1.0 0.0 $dur $cubicIn))
            }
        }
        'Explicit' {
            # Rotating 5-stage combo visuals so repeated swear hits look fresh & escalate every time!
            $expStyle = (($combo - 1) % 5)
            $cx = $sw / 2.0; $cy = $sh / 2.0

            if ($expStyle -eq 0 -or $expStyle -eq 4) {
                # Stage 1 (& Stage 5 Overdrive): Jagged Crimson-Orange Comic Starburst
                $bp = New-Object System.Windows.Shapes.Path
                $bp.Data = $script:FxBurstGeo; $bp.Stretch = 'Uniform'
                $sz = [Math]::Min(165.0, (98.0 + ($expStyle * 10.0)) * [Math]::Min(1.45, $sMult))
                $bp.Width = $sz; $bp.Height = $sz
                $bp.Fill = $script:FxBrushes['Exp1']; $bp.Stroke = $script:FxBrushes['Exp3']; $bp.StrokeThickness = 2.2
                $bp.RenderTransformOrigin = [System.Windows.Point]::new(0.5, 0.5)
                $grp = New-Object System.Windows.Media.TransformGroup
                $sc  = New-Object System.Windows.Media.ScaleTransform(0.22, 0.22)
                $rot = New-Object System.Windows.Media.RotateTransform(-16.0)
                $grp.Children.Add($sc); $grp.Children.Add($rot)
                $bp.RenderTransform = $grp
                [System.Windows.Controls.Canvas]::SetLeft($bp, $cx - ($sz / 2.0)); [System.Windows.Controls.Canvas]::SetTop($bp, $cy - ($sz / 2.0))
                $null = $fxCanvas.Children.Add($bp)
                $sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 0.22 1.38 220 $cubicOut))
                $sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 0.22 1.38 220 $cubicOut))
                $rot.BeginAnimation([System.Windows.Media.RotateTransform]::AngleProperty, (New-EaseAnim -16.0 22.0 440 $cubicOut))
                $bp.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 0.96 0.0 450 $cubicOut))
            }
            if ($expStyle -eq 1 -or $expStyle -eq 4) {
                # Stage 2 (& Stage 5): Dual Crossing Neon-Red / Gold X-Shock Slashes!
                foreach ($ang in @(-26.0, 26.0)) {
                    $bar = New-Object System.Windows.Controls.Border
                    $bw = [Math]::Min($sw - 140.0, 260.0 * [Math]::Min(1.45, $sMult))
                    $bar.Width = $bw; $bar.Height = 7.0; $bar.CornerRadius = [System.Windows.CornerRadius]::new(3.5)
                    $bar.Background = if ($ang -lt 0) { $script:FxBrushes['Exp1'] } else { $script:FxBrushes['Exp2'] }
                    $bar.BorderBrush = $script:FxBrushes['Exp3']; $bar.BorderThickness = [System.Windows.Thickness]::new(1.2)
                    $bar.RenderTransformOrigin = [System.Windows.Point]::new(0.5, 0.5)
                    $grp = New-Object System.Windows.Media.TransformGroup
                    $sc  = New-Object System.Windows.Media.ScaleTransform(0.10, 1.0)
                    $rot = New-Object System.Windows.Media.RotateTransform($ang)
                    $grp.Children.Add($sc); $grp.Children.Add($rot)
                    $bar.RenderTransform = $grp
                    [System.Windows.Controls.Canvas]::SetLeft($bar, $cx - ($bw / 2.0)); [System.Windows.Controls.Canvas]::SetTop($bar, $cy - 3.5)
                    $null = $fxCanvas.Children.Add($bar)
                    $sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 0.10 1.25 180 $cubicOut))
                    $bar.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 1.0 0.0 420 $cubicOut))
                }
            }
            if ($expStyle -eq 2) {
                # Stage 3: Radial Jagged Shock-Spikes shooting outward in 6 directions!
                for ($k = 0; $k -lt 6; $k++) {
                    $ang = ($k * 60.0) + $script:FxRng.Next(-10, 11)
                    $rad = $ang * [Math]::PI / 180.0
                    $sp = New-Object System.Windows.Shapes.Path
                    $sp.Data = $script:FxSpikeGeo; $sp.Stretch = 'Fill'
                    $sp.Width = 76.0 * [Math]::Min(1.4, $sMult); $sp.Height = 20.0 * [Math]::Min(1.3, $sMult)
                    $sp.Fill = if ($k % 2 -eq 0) { $script:FxBrushes['Exp2'] } else { $script:FxBrushes['Exp1'] }
                    $sp.Stroke = $script:FxBrushes['Exp3']; $sp.StrokeThickness = 1.2
                    $sp.RenderTransformOrigin = [System.Windows.Point]::new(0.5, 0.5)
                    $grp = New-Object System.Windows.Media.TransformGroup
                    $rot = New-Object System.Windows.Media.RotateTransform($ang)
                    $tr  = New-Object System.Windows.Media.TranslateTransform(0.0, 0.0)
                    $grp.Children.Add($rot); $grp.Children.Add($tr)
                    $sp.RenderTransform = $grp
                    [System.Windows.Controls.Canvas]::SetLeft($sp, $cx - ($sp.Width / 2.0)); [System.Windows.Controls.Canvas]::SetTop($sp, $cy - ($sp.Height / 2.0))
                    $null = $fxCanvas.Children.Add($sp)
                    $dist = 95.0 + ($sMult * 22.0)
                    $tr.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, (New-EaseAnim 0.0 ([Math]::Cos($rad) * $dist) 380 $cubicOut))
                    $tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 0.0 ([Math]::Sin($rad) * [Math]::Min(70.0, $dist * 0.65)) 380 $cubicOut))
                    $sp.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 1.0 0.0 420 $cubicOut))
                }
            }
            if ($expStyle -eq 3 -or $expStyle -eq 4) {
                # Stage 4 (& Stage 5): Spinning Double Shockwave Hexagons!
                for ($hIdx = 0; $hIdx -lt 2; $hIdx++) {
                    $hx = New-Object System.Windows.Shapes.Path
                    $hx.Data = $script:FxHexGeo; $hx.Stretch = 'Uniform'
                    $hsz = 92.0 + ($hIdx * 24.0)
                    $hx.Width = $hsz; $hx.Height = $hsz
                    $hx.Stroke = if ($hIdx -eq 0) { $script:FxBrushes['Exp1'] } else { $script:FxBrushes['Exp3'] }
                    $hx.StrokeThickness = if ($hIdx -eq 0) { 4.2 } else { 2.4 }
                    $hx.RenderTransformOrigin = [System.Windows.Point]::new(0.5, 0.5)
                    $grp = New-Object System.Windows.Media.TransformGroup
                    $sc  = New-Object System.Windows.Media.ScaleTransform(0.35, 0.35)
                    $rot = New-Object System.Windows.Media.RotateTransform($(if ($hIdx -eq 0) { 0.0 } else { 30.0 }))
                    $grp.Children.Add($sc); $grp.Children.Add($rot)
                    $hx.RenderTransform = $grp
                    [System.Windows.Controls.Canvas]::SetLeft($hx, $cx - ($hsz / 2.0)); [System.Windows.Controls.Canvas]::SetTop($hx, $cy - ($hsz / 2.0))
                    $null = $fxCanvas.Children.Add($hx)
                    $sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 0.35 (2.1 + ($hIdx * 0.4)) 460 $cubicOut))
                    $sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 0.35 (1.6 + ($hIdx * 0.3)) 460 $cubicOut))
                    $rot.BeginAnimation([System.Windows.Media.RotateTransform]::AngleProperty, (New-EaseAnim 0.0 $(if ($hIdx -eq 0) { 65.0 } else { -55.0 }) 460 $cubicOut))
                    $hx.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 0.96 0.0 480 $cubicOut))
                }
            }
            # Flying rebel sparks on every combo hit
            $shCnt = [Math]::Max(5, [int][Math]::Round(7 * $cMult))
            for ($i = 0; $i -lt $shCnt; $i++) {
                $el = New-Object System.Windows.Shapes.Path
                $el.Data = if ($i % 2 -eq 0) { $script:FxDiamondGeo } else { $script:FxStarGeo }
                $el.Stretch = 'Uniform'
                $sz = $script:FxRng.Next(7, 15); $el.Width = $sz; $el.Height = $sz
                $el.Fill = if ($i % 3 -eq 0) { $script:FxBrushes['Exp3'] } elseif ($i % 2 -eq 0) { $script:FxBrushes['Exp1'] } else { $script:FxBrushes['Exp2'] }
                $x = $cx + $script:FxRng.Next(-130, 131)
                $y = $cy + $script:FxRng.Next(-40, 41)
                [System.Windows.Controls.Canvas]::SetLeft($el, $x); [System.Windows.Controls.Canvas]::SetTop($el, $y)
                $tr = New-Object System.Windows.Media.TranslateTransform(0, 0)
                $el.RenderTransform = $tr
                $null = $fxCanvas.Children.Add($el)
                $dur = $script:FxRng.Next(360, 560)
                $tr.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, (New-EaseAnim 0.0 ([double]$script:FxRng.Next(-135, 136)) $dur $cubicOut))
                $tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 0.0 ([double]$script:FxRng.Next(-75, 76)) $dur $cubicOut))
                $el.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 1.0 0.0 $dur $cubicIn))
            }
        }
        'Ocean' {
            # Seamless parallax curling ocean waves (soft edge-faded water silhouettes + bright foam crests) rolling LEFT -> RIGHT!
            $waveFill1 = New-Object System.Windows.Media.LinearGradientBrush
            $waveFill1.StartPoint = [System.Windows.Point]::new(0, 0); $waveFill1.EndPoint = [System.Windows.Point]::new(0, 1)
            $waveFill1.GradientStops.Add((New-Object System.Windows.Media.GradientStop((Convert-HexToColor '#22D3EE' 225), 0.0)))
            $waveFill1.GradientStops.Add((New-Object System.Windows.Media.GradientStop((Convert-HexToColor '#0284C7' 175), 0.58)))
            $waveFill1.GradientStops.Add((New-Object System.Windows.Media.GradientStop((Convert-HexToColor '#0284C7' 0), 1.0)))
            $waveFill1.Freeze()

            $waveFill2 = New-Object System.Windows.Media.LinearGradientBrush
            $waveFill2.StartPoint = [System.Windows.Point]::new(0, 0); $waveFill2.EndPoint = [System.Windows.Point]::new(0, 1)
            $waveFill2.GradientStops.Add((New-Object System.Windows.Media.GradientStop((Convert-HexToColor '#38BDF8' 185), 0.0)))
            $waveFill2.GradientStops.Add((New-Object System.Windows.Media.GradientStop((Convert-HexToColor '#0369A1' 125), 0.65)))
            $waveFill2.GradientStops.Add((New-Object System.Windows.Media.GradientStop((Convert-HexToColor '#0369A1' 0), 1.0)))
            $waveFill2.Freeze()

            for ($wIdx = 0; $wIdx -lt 3; $wIdx++) {
                $wp = New-Object System.Windows.Shapes.Path
                if ($wIdx -lt 2) {
                    $wp.Data = $script:FxWaveGeo
                    $wp.Fill = if ($wIdx -eq 0) { $waveFill2 } else { $waveFill1 }
                    $wp.Stroke = $script:FxBrushes['Ocean3']
                    $wp.StrokeThickness = if ($wIdx -eq 1) { 2.2 } else { 1.1 }
                } else {
                    # Crisp bright sea-foam curling crest outline surging smoothly across the front!
                    $wp.Data = $script:FxWaveCrestGeo
                    $wp.Stroke = $script:FxBrushes['Ocean3']
                    $wp.StrokeThickness = 3.0
                    $wp.StrokeStartLineCap = 'Round'; $wp.StrokeEndLineCap = 'Round'
                }
                $wp.OpacityMask = $script:WaveFadeMask
                $wp.Stretch = 'Fill'
                $wp.Width  = [Math]::Min($sw - 40.0, 740.0 + ($wIdx * 30.0))
                $wp.Height = [Math]::Min(90.0, (54.0 + ($wIdx * 9.0)) * [Math]::Min(1.30, $sMult))
                $startX = 16.0
                $yPos   = $sh - $wp.Height - 12.0 - ($wIdx * 15.0)
                [System.Windows.Controls.Canvas]::SetLeft($wp, $startX)
                [System.Windows.Controls.Canvas]::SetTop($wp, [Math]::Max(16.0, $yPos))
                $tr = New-Object System.Windows.Media.TranslateTransform(-160.0, 0.0)
                $wp.RenderTransform = $tr
                $null = $fxCanvas.Children.Add($wp)
                # Parallax speeds: back wave rolls slower, front wave & foam crest surge faster!
                $dur = 860 - ($wIdx * 90)
                $fromX = -155.0 + ($wIdx * 20.0)
                $toX   = [Math]::Max(140.0, ($sw - $wp.Width - 20.0) + 145.0)
                $bobY  = if ($wIdx % 2 -eq 0) { -14.0 } else { 10.0 }
                $tr.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, (New-EaseAnim $fromX $toX $dur $cubicOut))
                $tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 0.0 $bobY $dur $cubicOut))
                $wp.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 0.96 0.0 $dur $cubicIn))
            }
            # Shimmering aqua foam spray arcing left -> right off the curling crests
            $foamCnt = [Math]::Max(7, [int][Math]::Round(9 * $cMult))
            for ($i = 0; $i -lt $foamCnt; $i++) {
                $el = New-Object System.Windows.Shapes.Ellipse
                $sz = $script:FxRng.Next(4, 10); $el.Width = $sz; $el.Height = $sz
                $el.Fill = if ($i % 3 -eq 0) { $script:FxBrushes['Ocean3'] } elseif ($i % 2 -eq 0) { $script:FxBrushes['Ocean1'] } else { $script:FxBrushes['Ocean2'] }
                $x = $script:FxRng.Next(45, [int]($sw * 0.62))
                $y = $script:FxRng.Next([int]($sh * 0.42), [int]($sh - 28))
                [System.Windows.Controls.Canvas]::SetLeft($el, $x); [System.Windows.Controls.Canvas]::SetTop($el, $y)
                $tr = New-Object System.Windows.Media.TranslateTransform(0, 0)
                $el.RenderTransform = $tr
                $null = $fxCanvas.Children.Add($el)
                $dur = $script:FxRng.Next(480, 780)
                $tr.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, (New-EaseAnim 0.0 ([double]$script:FxRng.Next(100, 210)) $dur $cubicOut))
                $tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 0.0 ([double]$script:FxRng.Next(-54, -14)) $dur $cubicOut))
                $el.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 0.96 0.0 $dur $cubicIn))
            }
        }
        'Joy' {
            # Cheerful golden-mint confetti dots popping upward
            for ($i = 0; $i -lt 8; $i++) {
                $el = New-Object System.Windows.Shapes.Ellipse
                $sz = $script:FxRng.Next(5, 9); $el.Width = $sz; $el.Height = $sz
                $el.Fill = if ($i % 2 -eq 0) { $script:FxBrushes['Joy1'] } else { $script:FxBrushes['Joy2'] }
                $x = $script:FxRng.Next(70, [int]($sw - 70)); $y = $script:FxRng.Next(95, [int]($sh - 35))
                [System.Windows.Controls.Canvas]::SetLeft($el, $x); [System.Windows.Controls.Canvas]::SetTop($el, $y)
                $tr = New-Object System.Windows.Media.TranslateTransform(0, 0)
                $el.RenderTransform = $tr
                $null = $fxCanvas.Children.Add($el)
                $dur = $script:FxRng.Next(520, 800)
                $tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 0.0 -95.0 $dur $cubicOut))
                $tr.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, (New-EaseAnim 0.0 ([double]$script:FxRng.Next(-35, 36)) $dur $cubicOut))
                $el.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 0.95 0.0 $dur $cubicIn))
            }
        }
    }

    $script:FxHideTimer.Stop()
    $script:FxHideTimer.Interval = [TimeSpan]::FromMilliseconds(920)
    $script:FxHideTimer.Start()
}

# Sleek Sonic Bass Wave + Glowing Floor Lightbar FX (anchors around Subtitles, or bottom-center floor when no subtitles!)
$script:RollingPeak    = 0.25
$script:LastDrumFxUtc  = [DateTimeOffset]::MinValue
$script:DrumCombo      = 1
$script:SonicArcGeo    = [System.Windows.Media.Geometry]::Parse('M 30,138 Q 410,18 790,138')
$script:SonicArcGeo.Freeze()

function Trigger-DrumHitFx([double]$Strength = 0.85, [switch]$Force) {
    if (-not $script:Settings.DrumHitFx -and -not $Force) { return }
    # Pause continuous bass-drop layered repaints only when throttling in-game
    if ((Test-ShouldThrottleInGame) -and -not $Force) { return }
    $bScale = [double]$script:Settings.BassFxScale
    if ($bScale -le 0.02 -and -not $Force) { return }
    if ($bScale -le 0.02) { $bScale = 0.55 }
    $cfg = Get-FxIntensityConfig
    $now = [DateTimeOffset]::UtcNow
    $elapsedMs = ($now - $script:LastDrumFxUtc).TotalMilliseconds
    $isDrumChain = ($elapsedMs -lt 1600)
    $cdMs = if ($script:InFullscreenGame -and -not $Force) { 750 } elseif ($isDrumChain) { 460 } else { [Math]::Max(550, [int][Math]::Round($cfg.CooldownMs * 0.90)) }
    if (-not $Force -and ($elapsedMs -lt $cdMs)) { return }
    $script:LastDrumFxUtc = $now

    $mood = Get-ActiveSongMoodProfile
    $verseChorusBass = if ($script:Settings.ContextMoodFx) {
        if ($script:RollingPeak -lt 0.22) { 0.78 } elseif ($script:RollingPeak -gt 0.55) { 1.15 } else { 1.0 }
    } else { 1.0 }
    $bScale = [Math]::Min(1.0, [Math]::Max(0.12, $bScale * $mood.BassMult * $verseChorusBass))
    $bassTintHex = if ($script:Settings.ContextMoodFx -and -not [string]::IsNullOrWhiteSpace($mood.TintHex)) { $mood.TintHex } else { $script:ActiveAccentHex }
    if ($isDrumChain) { $script:DrumCombo = [Math]::Min(3, $script:DrumCombo + 1) } else { $script:DrumCombo = 1 }
    $dCombo = $script:DrumCombo
    $dBoost = 1.0 + (($dCombo - 1) * 0.18)
    $sMult  = [Math]::Min(1.85, (0.55 + ($bScale * 1.15)) * $dBoost)
    $cubicOut = New-Object System.Windows.Media.Animation.CubicEase
    $cubicOut.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseOut
    $cubicIn = New-Object System.Windows.Media.Animation.CubicEase
    $cubicIn.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseIn
    $backOut = New-Object System.Windows.Media.Animation.BackEase
    $backOut.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseOut
    $backOut.Amplitude = 0.55

    # Glowing Mood/Accent -> White -> Mood/Accent gradient
    $waveGrad = New-Object System.Windows.Media.LinearGradientBrush
    $waveGrad.StartPoint = [System.Windows.Point]::new(0, 0.5); $waveGrad.EndPoint = [System.Windows.Point]::new(1, 0.5)
    $waveGrad.GradientStops.Add((New-Object System.Windows.Media.GradientStop((Convert-HexToColor $bassTintHex 0), 0.0)))
    $waveGrad.GradientStops.Add((New-Object System.Windows.Media.GradientStop((Convert-HexToColor $bassTintHex 220), 0.25)))
    $waveGrad.GradientStops.Add((New-Object System.Windows.Media.GradientStop((Convert-HexToColor '#FFFFFF' 240), 0.50)))
    $waveGrad.GradientStops.Add((New-Object System.Windows.Media.GradientStop((Convert-HexToColor $bassTintHex 220), 0.75)))
    $waveGrad.GradientStops.Add((New-Object System.Windows.Media.GradientStop((Convert-HexToColor $bassTintHex 0), 1.0)))
    $waveGrad.Freeze()

    $accBrush   = New-HexBrush $bassTintHex 220; $accBrush.Freeze()
    $whiteBrush = New-HexBrush '#FFFFFF' 235; $whiteBrush.Freeze()

    # WHEN MOVIE SUBTITLES ARE VISIBLE: Smooth elastic bass bounce RIGHT INSIDE the subtitle box (scaled by BassFxScale!)
    if ($subtitleWindow.IsVisible) {
        $bw = if ($subContentPad.ActualWidth -gt 0) { $subContentPad.ActualWidth } else { 700.0 }
        $bh = if ($subContentPad.ActualHeight -gt 0) { $subContentPad.ActualHeight } else { 88.0 }
        if ($subFxCanvas.Children.Count -gt 24) { $subFxCanvas.Children.Clear() }

        # 1) Soft scaled inner radial bass bloom + gentle rim highlight
        $rimAlpha = [byte][Math]::Min(230, [int](75 + ($bScale * 135)))
        $subBackdrop.BorderBrush = New-HexBrush $bassTintHex $rimAlpha
        $glowAlpha = [byte][Math]::Min(135, [int](30 + ($bScale * 90)))
        $innerGlow = New-Object System.Windows.Media.RadialGradientBrush
        $innerGlow.Center = [System.Windows.Point]::new(0.5, 1.0); $innerGlow.GradientOrigin = [System.Windows.Point]::new(0.5, 1.0)
        $innerGlow.RadiusX = 0.62; $innerGlow.RadiusY = 0.90
        $innerGlow.GradientStops.Add((New-Object System.Windows.Media.GradientStop((Convert-HexToColor $bassTintHex $glowAlpha), 0.0)))
        $innerGlow.GradientStops.Add((New-Object System.Windows.Media.GradientStop((Convert-HexToColor $bassTintHex 0), 1.0)))
        $innerGlow.Freeze()
        $subBeatFlash.Background = $innerGlow
        $subBeatFlash.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim ([Math]::Min(0.95, 0.35 + ($bScale * 0.60))) 0.0 420 $cubicOut))

        # 2) Elastic Bouncing Inner Sonic Arc right inside the subtitle box!
        $inArc = New-Object System.Windows.Shapes.Path
        $inArc.Data = $script:SonicArcGeo; $inArc.Stretch = 'Fill'
        $inArc.Width = $bw - 40; $inArc.Height = [Math]::Max(24.0, $bh * (0.35 + ($bScale * 0.50)))
        $inArc.Stroke = $waveGrad; $inArc.StrokeThickness = 2.0 + ($bScale * 2.5)
        $inArc.StrokeStartLineCap = 'Round'; $inArc.StrokeEndLineCap = 'Round'
        $inArc.RenderTransformOrigin = [System.Windows.Point]::new(0.5, 1.0)
        $iasc = New-Object System.Windows.Media.ScaleTransform(0.40, 0.10)
        $inArc.RenderTransform = $iasc
        [System.Windows.Controls.Canvas]::SetLeft($inArc, 20)
        [System.Windows.Controls.Canvas]::SetTop($inArc, $bh - $inArc.Height - 2)
        $null = $subFxCanvas.Children.Add($inArc)
        $iasc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 0.40 0.98 380 $backOut))
        $iasc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 0.12 0.92 340 $backOut))
        $inArc.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim ([Math]::Min(0.95, 0.30 + ($bScale * 0.65))) 0.0 460 $cubicOut))

        # 3) Clean Bouncing Inner Sparks (count & bounce height scaled directly by BassFxScale; lighter in fullscreen games!)
        $inCount = [Math]::Max(2, [int][Math]::Round(2 + ($bScale * 8 * $dBoost)))
        if ($script:InFullscreenGame -and -not $Force) { $inCount = [Math]::Min(3, $inCount) }
        for ($i = 0; $i -lt $inCount; $i++) {
            $p = New-Object System.Windows.Shapes.Path
            $p.Data = if ($i % 3 -eq 0) { $script:FxStarGeo } else { $script:FxDiamondGeo }
            $p.Stretch = 'Uniform'
            $sz = [Math]::Min(13.0, [Math]::Round(4.5 + ($bScale * 6.5), 1))
            $p.Width = $sz; $p.Height = $sz
            $p.Fill = if ($i % 2 -eq 0) { $whiteBrush } else { $accBrush }
            $x = $script:FxRng.Next(24, [int][Math]::Max(40, $bw - 30))
            $y = $bh - 8
            [System.Windows.Controls.Canvas]::SetLeft($p, $x); [System.Windows.Controls.Canvas]::SetTop($p, $y)
            $tr = New-Object System.Windows.Media.TranslateTransform(0, 0)
            $p.RenderTransform = $tr
            $null = $subFxCanvas.Children.Add($p)
            $rise = -1.0 * $script:FxRng.Next([int]($bh * 0.30), [int][Math]::Max(32, $bh * (0.45 + ($bScale * 0.48))))
            $drift = [double]$script:FxRng.Next(-24, 25)
            $dur = $script:FxRng.Next(360, 560)
            $tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 0.0 $rise $dur $backOut))
            $tr.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, (New-EaseAnim 0.0 $drift $dur $cubicOut))
            $p.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim ([Math]::Min(0.95, 0.35 + ($bScale * 0.60))) 0.0 $dur $cubicIn))
        }

        # 4) Elastic spring bounce on the subtitle box scaled cleanly by BassFxScale!
        $thumpScale = 1.0 + (0.012 + ($bScale * 0.036))
        if ($subBackdropScale) {
            $subBackdropScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim $thumpScale 1.0 240 $backOut))
            $subBackdropScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim $thumpScale 1.0 240 $backOut))
        }
        $script:SubFxClearTimer.Stop(); $script:SubFxClearTimer.Start()
        return
    }

    # NO SUBTITLES VISIBLE -> Anchor sleekly along the bottom-center stage floor of the monitor (NEVER near Dynamic Island!)
    $fw = [Math]::Min(1380.0, 960.0 + (($dCombo - 1) * 130.0))
    $fh = [Math]::Min(340.0,  220.0 + (($dCombo - 1) * 38.0))
    Ensure-FxWindowReady -BottomFloor -OverrideW $fw -OverrideH $fh

    if ($fxCanvas.Children.Count -gt 45) { $fxCanvas.Children.Clear() }
    $fxCanvas.Opacity = [Math]::Min(1.0, $cfg.Opacity * (1.0 + (($dCombo - 1) * 0.08)))

    # Seamless bottom-centered elliptical radial bass bloom (fades to 0% alpha well before left/right/top edges = zero box outline!)
    $bassAura = New-Object System.Windows.Media.RadialGradientBrush
    $bassAura.Center = [System.Windows.Point]::new(0.5, 1.0)
    $bassAura.GradientOrigin = [System.Windows.Point]::new(0.5, 1.0)
    $bassAura.RadiusX = 0.45; $bassAura.RadiusY = 0.80
    $bassAura.GradientStops.Add((New-Object System.Windows.Media.GradientStop((Convert-HexToColor $bassTintHex 125), 0.0)))
    $bassAura.GradientStops.Add((New-Object System.Windows.Media.GradientStop((Convert-HexToColor $bassTintHex 45), 0.50)))
    $bassAura.GradientStops.Add((New-Object System.Windows.Media.GradientStop((Convert-HexToColor $bassTintHex 0), 1.0)))
    $bassAura.Freeze()
    $fxEdgeGlow.Background = $bassAura
    $fxEdgeGlow.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim ($cfg.Opacity * 0.90) 0.0 540 $cubicOut))

    # 1) Sleek Glowing Horizontal Bass Floor Lightbar (strictly inside bounds — never clips!)
    $bar = New-Object System.Windows.Controls.Border
    $barH = [Math]::Min(8.5, 4.5 * $sMult)
    $bar.Width = $fw - 120; $bar.Height = $barH
    $bar.CornerRadius = [System.Windows.CornerRadius]::new($barH / 2.0)
    $bar.Background = $waveGrad
    $bar.RenderTransformOrigin = [System.Windows.Point]::new(0.5, 0.5)
    $bsc = New-Object System.Windows.Media.ScaleTransform(0.20, 1.0)
    $bar.RenderTransform = $bsc
    [System.Windows.Controls.Canvas]::SetLeft($bar, 60)
    [System.Windows.Controls.Canvas]::SetTop($bar, $fh - $barH - 12)
    $null = $fxCanvas.Children.Add($bar)
    $bsc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 0.20 1.00 460 $cubicOut))
    $bar.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 1.0 0.0 540 $cubicOut))

    # 2) Twin Centered, Bounds-Safe Curved Acoustic Sonic Wave Arcs (Stretch=Fill so they ALWAYS center & never clip!)
    for ($wIdx = 0; $wIdx -lt 2; $wIdx++) {
        $arc = New-Object System.Windows.Shapes.Path
        $arc.Data = $script:SonicArcGeo
        $arc.Stretch = 'Fill'
        $arc.Width  = $fw - 120
        $arc.Height = $fh - 46
        $arc.Stroke = $waveGrad
        $baseThick = if ($wIdx -eq 0) { 4.2 } else { 2.2 }
        $arc.StrokeThickness = [Math]::Min(9.0, $baseThick * $sMult)
        $arc.StrokeStartLineCap = 'Round'; $arc.StrokeEndLineCap = 'Round'
        $arc.RenderTransformOrigin = [System.Windows.Point]::new(0.5, 1.0)
        $asc = New-Object System.Windows.Media.ScaleTransform(0.45, 0.15)
        $arc.RenderTransform = $asc
        [System.Windows.Controls.Canvas]::SetLeft($arc, 60)
        [System.Windows.Controls.Canvas]::SetTop($arc, 24)
        $null = $fxCanvas.Children.Add($arc)
        $dur = if ($wIdx -eq 0) { 520 } else { 640 }
        $endY = if ($wIdx -eq 0) { 0.80 } else { 0.94 }
        $startOp = if ($wIdx -eq 0) { 0.95 } else { 0.72 }
        $asc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 0.45 0.98 $dur $cubicOut))
        $asc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 0.15 $endY $dur $cubicOut))
        $arc.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim $startOp 0.0 $dur $cubicOut))
    }

    # 3) Rising Glowing Bass Sparks (clamped cleanly inside window height so none clip off top!)
    $sparks = [Math]::Max(4, [int][Math]::Round(7 * [Math]::Min(2.4, $cfg.CountMult * $dBoost)))
    for ($i = 0; $i -lt $sparks; $i++) {
        $p = New-Object System.Windows.Shapes.Path
        $p.Data = $script:FxDiamondGeo; $p.Stretch = 'Uniform'
        $sz = [Math]::Min(22.0, [Math]::Round($script:FxRng.Next(6, 12) * $sMult, 1)); $p.Width = $sz; $p.Height = $sz
        $p.Fill = if ($i % 2 -eq 0) { $whiteBrush } else { $accBrush }
        $x = $script:FxRng.Next(120, [int]($fw - 120))
        $y = $fh - $sz - 22
        [System.Windows.Controls.Canvas]::SetLeft($p, $x); [System.Windows.Controls.Canvas]::SetTop($p, $y)
        $tr = New-Object System.Windows.Media.TranslateTransform(0, 0)
        $p.RenderTransform = $tr
        $null = $fxCanvas.Children.Add($p)
        $maxRise = [Math]::Max(45, [int]($y - 26))
        $rise = -1.0 * $script:FxRng.Next([Math]::Min(55, $maxRise), $maxRise + 1)
        $drift = [double]$script:FxRng.Next(-38, 39)
        $dur = $script:FxRng.Next(440, 680)
        $tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 0.0 $rise $dur $cubicOut))
        $tr.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, (New-EaseAnim 0.0 $drift $dur $cubicOut))
        $p.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 0.96 0.0 $dur $cubicIn))
    }

    # 4) Subtle physical bass micro-thump on the subtitle bar (or card) so you FEEL the kick!
    $thumpScale = 1.0 + (0.030 * $cfg.WordMult)
    if ($subtitleWindow.IsVisible -and $subBackdropScale) {
        $subBackdropScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim $thumpScale 1.0 200 $cubicOut))
        $subBackdropScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim $thumpScale 1.0 200 $cubicOut))
    } elseif ($script:IsCardShown -and -not $script:IsMicroMode -and -not $script:IsCustomizing) {
        $cardScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim (1.0 + (0.020 * $cfg.WordMult)) 1.0 180 $cubicOut))
        $cardScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim (1.0 + (0.020 * $cfg.WordMult)) 1.0 180 $cubicOut))
    }

    $script:FxHideTimer.Stop()
    $script:FxHideTimer.Interval = [TimeSpan]::FromMilliseconds(720)
    $script:FxHideTimer.Start()
}

$script:IsDraggingSubtitle = $false
$script:IsDraggingWidget   = $false

function Position-SubtitleWindow {
    if ($script:IsDraggingSubtitle) { return }
    $subtitleWindow.UpdateLayout()
    $w = if ($subtitleWindow.ActualWidth -gt 0) { $subtitleWindow.ActualWidth } else { $subtitleWindow.Width }
    $h = if ($subtitleWindow.ActualHeight -gt 0) { $subtitleWindow.ActualHeight } else { 86 }
    $wa = [System.Windows.SystemParameters]::WorkArea
    if ($script:Settings.SubtitleLeft -ge 0 -and $script:Settings.SubtitleTop -ge 0) {
        $subtitleWindow.Left = [Math]::Max($wa.Left + 4, [Math]::Min($wa.Right - $w - 4, $script:Settings.SubtitleLeft))
        $subtitleWindow.Top  = [Math]::Max($wa.Top + 4,  [Math]::Min($wa.Bottom - $h - 4, $script:Settings.SubtitleTop))
    } else {
        $subtitleWindow.Left = $wa.Left + (($wa.Width - $w) / 2.0)
        $subtitleWindow.Top  = $wa.Bottom - $h - 28
    }
}

$subtitleWindow.Add_MouseLeftButtonDown({
    $script:IsDraggingSubtitle = $true
    $wasEq = $script:EqRunning
    if ($wasEq) { Stop-Equalizer }
    try {
        $subtitleWindow.DragMove()
        $script:Settings.SubtitleLeft = [Math]::Round($subtitleWindow.Left, 1)
        $script:Settings.SubtitleTop  = [Math]::Round($subtitleWindow.Top, 1)
        Save-Settings
    } catch {}
    finally {
        $script:IsDraggingSubtitle = $false
        if ($wasEq -and $script:WasPlaying) { Start-Equalizer }
    }
})

function Update-SubtitleWindowVisibility {
    if ($script:IsDraggingSubtitle) { return }
    $useSubtitles = ($script:Settings.SubtitleMode -or ($script:Settings.DynamicIsland -and $script:Settings.ShowLyrics))
    $shouldShow = ($useSubtitles -and $script:WasPlaying -and $script:CurrentLyrics.Count -gt 0 -and -not [string]::IsNullOrWhiteSpace($subLine1.Text))
    if ($shouldShow) {
        # Only run layout positioning & Win32 style/topmost setup when transitioning hidden -> visible (never 60x/sec while already visible!)
        if (-not $subtitleWindow.IsVisible) {
            Position-SubtitleWindow
            $subtitleWindow.Show()
            $subtitleWindow.Topmost = $true
            $shwnd = (New-Object System.Windows.Interop.WindowInteropHelper($subtitleWindow)).Handle
            if ($shwnd -ne [IntPtr]::Zero) {
                $autoActive = ($script:Settings.AutoClickThrough -and [Win32Overlay]::IsFullscreenAppFocused($shwnd))
                $effective  = ($script:Settings.ClickThrough -or $autoActive)
                [Win32Overlay]::ApplyGamingWindowStyle($shwnd, $effective, $false)
                [Win32Overlay]::ShowWindow($shwnd, [Win32Overlay]::SW_SHOWNOACTIVATE) | Out-Null
                [Win32Overlay]::SetWindowPos($shwnd, [Win32Overlay]::HWND_TOPMOST, 0, 0, 0, 0,
                    ([Win32Overlay]::SWP_NOMOVE -bor [Win32Overlay]::SWP_NOSIZE -bor [Win32Overlay]::SWP_NOACTIVATE -bor [Win32Overlay]::SWP_SHOWWINDOW)) | Out-Null
            }
        }
    } else {
        if ($subtitleWindow.IsVisible) { $subtitleWindow.Hide() }
    }
}

# Pixel-perfect rounded corner clip on CardInnerGrid so no child (blur, sheen, lyrics, auto-hide bar) ever pokes outside the rounded box edges
function Update-CardClip {
    $w = $cardInnerGrid.ActualWidth
    $h = $cardInnerGrid.ActualHeight
    if ($w -gt 0 -and $h -gt 0) {
        $clip = New-Object System.Windows.Media.RectangleGeometry([System.Windows.Rect]::new(0, 0, $w, $h), 19.5, 19.5)
        $clip.Freeze()
        $cardInnerGrid.Clip = $clip
    }
}
$cardInnerGrid.Add_SizeChanged({ Update-CardClip })

# Animation helper (full 60fps when SmoothInGameFx is enabled, throttled in Low-GPU mode)
function New-EaseAnim([double]$From, [double]$To, [int]$DurationMs, $Ease) {
    $anim = New-Object System.Windows.Media.Animation.DoubleAnimation
    $anim.From = $From; $anim.To = $To
    $anim.Duration = [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds($DurationMs))
    if ($null -ne $Ease) { $anim.EasingFunction = $Ease }
    $fps = if ((Test-ShouldThrottleInGame) -or $script:Settings.GameModeLowGpu) { 30 } else { 60 }
    [System.Windows.Media.Animation.Timeline]::SetDesiredFrameRate($anim, $fps)
    return $anim
}

$script:InFullscreenGame    = $false
$script:LastMainEffClick    = $null
$script:LastMainCustomState = $null
$script:LastSubEffClick     = $null
$script:LastTopmostPinUtc   = [DateTimeOffset]::MinValue
$script:LastSubGlowProg     = -1.0

# Real-Time 30fps Audio-Synced Beat & Transient Engine (ultra-light CPU & zero GPU contention!)
$script:BeatTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:BeatTimer.Interval = [TimeSpan]::FromMilliseconds(33)
$script:BarLevels = @(0.22, 0.22, 0.22, 0.22, 0.22, 0.22, 0.22)
$script:BeatPhase = 0.0
$script:PrevPeak  = 0.0
$script:BandWeights = @(0.62, 0.85, 1.00, 0.94, 0.88, 0.72, 0.56)

# Intelligent Real-Time Audio Sync Listener state (resets per track)
$script:AutoTrackOffsetSec = 0.0
$script:QuietFrameCount    = 0
$script:AudioLineProg      = 0.0
$script:LastWordTickMs     = 0L
$script:WordTickSw         = [System.Diagnostics.Stopwatch]::StartNew()

function Get-RawSongSecond {
    $pos = $script:TrackBasePosition.TotalSeconds
    if ($script:WasPlaying) {
        $delta = ([DateTimeOffset]::UtcNow - $script:TrackBaseTimeUtc).TotalSeconds
        if ($delta -gt 0 -and $delta -lt 3600) { $pos += $delta }
    }
    return $pos
}

function Get-LiveSongSecond {
    return (Get-RawSongSecond)
}

$script:BeatTimer.Add_Tick({
    try {
    if ($script:IsDraggingSubtitle -or $script:IsDraggingWidget) { return }
    if ((-not $script:IsCardShown -and -not $subtitleWindow.IsVisible) -or -not $script:WasPlaying) { return }

    # Fullscreen throttle path (only active when SmoothInGameFx is OFF or Gaming Mode is ON)
    $throttleNow = Test-ShouldThrottleInGame
    if (-not $throttleNow) {
        $peak = [double][SpotifyAudioMixer]::GetSpotifyPeak()
        $script:BeatPhase += 0.14

        # 1:1 Rising-Edge Audio Attack Detector (catches kick/snare/bass-drop leading edge within ~16ms!)
        $rise  = $peak - $script:PrevPeak
        $spike = $peak - $script:RollingPeak
        $script:PrevPeak    = $peak
        $script:RollingPeak = ($script:RollingPeak * 0.92) + ($peak * 0.08)
        if ($script:Settings.DrumHitFx -and $peak -gt 0.42 -and $spike -gt 0.10 -and ($rise -gt 0.13 -or $spike -gt 0.18)) {
            Trigger-DrumHitFx $peak
        }

        # Drive ONLY visible spectrum bars (skip hidden 7 card bars in Island mode, skip hidden 5 island bars in Card mode!)
        for ($i = 0; $i -lt 7; $i++) {
            $wave = 0.78 + 0.22 * [Math]::Sin($script:BeatPhase + ($i * 1.15))
            $target = [Math]::Min(1.0, [Math]::Max(0.18, ($peak * 1.35 * $script:BandWeights[$i] * $wave) + 0.16))
            $cur = $script:BarLevels[$i]
            $next = if ($target -gt $cur) { $cur + (($target - $cur) * 0.36) } else { $cur + (($target - $cur) * 0.11) }
            $script:BarLevels[$i] = $next
            if ($script:IsCardShown) {
                if ($script:IsMicroMode) {
                    if ($i -ge 1 -and $i -le 5) { $microScales[$i - 1].ScaleY = $next }
                } else {
                    $eqScales[$i].ScaleY = $next
                }
            }
        }
    } else {
        $peak = 0.0
    }

    # Pure-Clock Lyric Line & Word Spotlight (locked directly to Spotify's 6ms clock — zero artificial drift!)
    if ($script:CurrentLyrics.Count -gt 0 -and ($script:Settings.ShowLyrics -or $script:Settings.SubtitleMode)) {
        $livePos = Get-LiveSongSecond
        Render-LyricsAtSecond $livePos

        $lMode = $script:Settings.LyricVisualMode
        if ($script:CurrentLyricIsReal -and $lMode -ne 'Classic' -and $script:CurrentWordItems.Count -gt 0) {
            $span = [Math]::Max(0.45, ($script:CurrentLyricEndSec - $script:CurrentLyricStartSec))
            $kProg = [Math]::Min(1.0, [Math]::Max(0.0, ($livePos - $script:CurrentLyricStartSec) / $span))

            if (-not $throttleNow) {
                $progStep = if ($script:Settings.GameModeLowGpu) { 0.08 } else { 0.015 }
                if ($subtitleWindow.IsVisible -and [Math]::Abs($kProg - $script:LastSubGlowProg) -ge $progStep) {
                    $script:LastSubGlowProg = $kProg
                    $subLyricGlowScale.ScaleX = [Math]::Max(0.04, $kProg)
                }
                if ($script:IsCardShown -and -not $script:IsMicroMode -and $lyricsSection.Visibility -eq [System.Windows.Visibility]::Visible) {
                    $lyricBarScale.ScaleY = [Math]::Min(1.12, 0.78 + ($peak * 0.38))
                }
            }

            $wIdx = 0
            for ($i = 0; $i -lt $script:CurrentWordItems.Count; $i++) {
                $wi = $script:CurrentWordItems[$i]
                if ($wi.WordSec -ge 0.0) {
                    if ($livePos -ge $wi.WordSec) { $wIdx = $i } else { break }
                } else {
                    if ($kProg -ge $wi.StartNorm) { $wIdx = $i } else { break }
                }
            }
            if ($wIdx -ne $script:LastActiveWordIdx) {
                $script:LastActiveWordIdx = $wIdx
                Highlight-ActiveLyricWord $wIdx
            }
        }
    }

    # Subtle beat-synced pulse on the album art halo (skipped in fullscreen games & Low-GPU Game Mode)
    if (-not $script:InFullscreenGame -and -not $script:Settings.GameModeLowGpu -and -not $script:IsMicroMode -and $script:IsCardShown) {
        $halo = 0.95 + ($peak * 0.16)
        $artGlowScale.ScaleX = $halo
        $artGlowScale.ScaleY = $halo
    }
    } catch {}
})

function Start-Equalizer {
    if ($script:EqRunning -or (-not $script:IsCardShown -and -not $subtitleWindow.IsVisible)) { return }
    $script:EqRunning = $true
    $script:BeatTimer.Start()
}

function Stop-Equalizer {
    if (-not $script:EqRunning) { return }
    $script:EqRunning = $false
    $script:BeatTimer.Stop()
    for ($i = 0; $i -lt $eqScales.Count; $i++) {
        $script:BarLevels[$i] = 0.22
        $eqScales[$i].ScaleY = 0.22
    }
    foreach ($ms in $microScales) { $ms.ScaleY = 0.22 }
    $artGlowScale.ScaleX = 1.0; $artGlowScale.ScaleY = 1.0
    $lyricBarScale.ScaleY = 1.0
}

function Play-TrackChangeAnimation {
    $cubicOut = New-Object System.Windows.Media.Animation.CubicEase
    $cubicOut.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseOut
    $backOut = New-Object System.Windows.Media.Animation.BackEase
    $backOut.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseOut
    $backOut.Amplitude = 0.45
    $artScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 0.88 1.0 340 $backOut))
    $artScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 0.88 1.0 340 $backOut))
    $trackInfoPanel.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 0.0 1.0 260 $cubicOut))
    $trackInfoTranslate.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, (New-EaseAnim 10.0 0.0 280 $cubicOut))
}

function Position-Window {
    $window.UpdateLayout()
    $w = if ($window.ActualWidth -gt 0) { $window.ActualWidth } else { $window.Width }
    $h = if ($window.ActualHeight -gt 0) { $window.ActualHeight } else { 150 }
    $wa = [System.Windows.SystemParameters]::WorkArea
    $pad = 8

    if ($script:Settings.HasCustomPos -and $script:Settings.CustomLeft -ge 0 -and $script:Settings.CustomTop -ge 0) {
        $window.Left = [Math]::Max($wa.Left + 4, [Math]::Min($wa.Right - $w - 4, $script:Settings.CustomLeft))
        $window.Top  = [Math]::Max($wa.Top + 4,  [Math]::Min($wa.Bottom - $h - 4, $script:Settings.CustomTop))
        return
    }
    switch ($script:Settings.CornerPosition) {
        'TopCenter'   { $window.Left = $wa.Left + (($wa.Width - $w) / 2.0); $window.Top = $wa.Top + $pad }
        'BottomRight' { $window.Left = $wa.Right - $w - $pad; $window.Top = $wa.Bottom - $h - $pad }
        'BottomLeft'  { $window.Left = $wa.Left + $pad;       $window.Top = $wa.Bottom - $h - $pad }
        'TopRight'    { $window.Left = $wa.Right - $w - $pad; $window.Top = $wa.Top + $pad }
        'TopLeft'     { $window.Left = $wa.Left + $pad;       $window.Top = $wa.Top + $pad }
    }
}

function Reset-CardTransforms {
    $animRoot.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null)
    $cardTranslate.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, $null)
    $cardTranslate.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, $null)
    $cardScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, $null)
    $cardScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, $null)
    $cardTranslate.X = 0; $cardTranslate.Y = 0; $cardScale.ScaleX = 1; $cardScale.ScaleY = 1
}

function Start-AutoHideBar([int]$DurationMs) {
    $script:HideTimer.Stop()
    $autoHideScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, $null)
    $autoHideScale.ScaleX = 1.0

    if ($script:Settings.IsPinned -or $script:IsHovering -or $script:IsCustomizing) { return }

    $barAnim = New-EaseAnim 1.0 0.0 $DurationMs $null
    $autoHideScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, $barAnim)

    $script:HideTimer.Interval = [TimeSpan]::FromMilliseconds($DurationMs)
    $script:HideTimer.Start()
}

function Pause-AutoHideBar {
    $script:HideTimer.Stop()
    $autoHideScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, $null)
    $autoHideScale.ScaleX = 1.0
}

function Update-EffectiveClickThrough {
    $hwnd = (New-Object System.Windows.Interop.WindowInteropHelper($window)).Handle
    $cameraLocked = [Win32Overlay]::IsCameraLocked()
    $now = [DateTimeOffset]::UtcNow
    if ($hwnd -ne [IntPtr]::Zero) {
        $inGameNow = [Win32Overlay]::IsFullscreenAppFocused($hwnd)
        # Auto-switch BeatTimer to ultra-light 90ms lyric-only cadence during fullscreen DirectX games (zero DWM/GPU contention!)
        if ($inGameNow -ne $script:InFullscreenGame) {
            $script:InFullscreenGame = $inGameNow
            Update-BeatTimerCadence
            if (Test-ShouldThrottleInGame) {
                if ($fxWindow.IsVisible) { $fxCanvas.Children.Clear(); $fxWindow.Hide() }
                if ($subFxCanvas) { $subFxCanvas.Children.Clear() }
            }
            # Re-pin topmost once on game focus transition
            [Win32Overlay]::SetWindowPos($hwnd, [Win32Overlay]::HWND_TOPMOST, 0, 0, 0, 0,
                ([Win32Overlay]::SWP_NOMOVE -bor [Win32Overlay]::SWP_NOSIZE -bor [Win32Overlay]::SWP_NOACTIVATE)) | Out-Null
            $script:LastTopmostPinUtc = $now
        } elseif ($inGameNow -and ($now - $script:LastTopmostPinUtc).TotalSeconds -ge 10.0) {
            # Gentle 10s topmost heartbeat instead of frequent DWM Z-order flushes!
            [Win32Overlay]::SetWindowPos($hwnd, [Win32Overlay]::HWND_TOPMOST, 0, 0, 0, 0,
                ([Win32Overlay]::SWP_NOMOVE -bor [Win32Overlay]::SWP_NOSIZE -bor [Win32Overlay]::SWP_NOACTIVATE)) | Out-Null
            $script:LastTopmostPinUtc = $now
        }

        $autoActive = ($script:Settings.AutoClickThrough -and $inGameNow)
        $effective = (($script:Settings.ClickThrough -or $autoActive -or $cameraLocked) -and -not $script:IsCustomizing)
        # ONLY call SetWindowLong when click-through or customize state actually changed (zero periodic DWM stutter!)
        if ($effective -ne $script:LastMainEffClick -or $script:IsCustomizing -ne $script:LastMainCustomState) {
            $script:LastMainEffClick    = $effective
            $script:LastMainCustomState = $script:IsCustomizing
            [Win32Overlay]::ApplyGamingWindowStyle($hwnd, $effective, $script:IsCustomizing)
        }
    }
    if ($subtitleWindow.IsVisible) {
        $shwnd = (New-Object System.Windows.Interop.WindowInteropHelper($subtitleWindow)).Handle
        if ($shwnd -ne [IntPtr]::Zero) {
            $subEff = ($script:Settings.ClickThrough -or $script:InFullscreenGame -or $cameraLocked)
            if ($subEff -ne $script:LastSubEffClick) {
                $script:LastSubEffClick = $subEff
                [Win32Overlay]::ApplyGamingWindowStyle($shwnd, $subEff, $false)
            }
        }
    } else {
        $script:LastSubEffClick = $null
    }
}

function Get-FullWidgetWidth {
    switch ($script:Settings.WidgetSize) {
        'Compact' { return 368 }
        'Wide'    { return 508 }
        default   { return 434 }
    }
}

function Enter-MicroPill {
    if ($script:IsMicroMode -or $script:IsCustomizing) { return }
    $script:IsMicroMode = $true
    Pause-AutoHideBar

    $animRoot.RenderTransformOrigin = [System.Windows.Point]::new(0.5, 0.0)
    $cardScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, $null)
    $cardScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, $null)
    $cardScale.ScaleX = 1.10
    $cardScale.ScaleY = 1.12

    $fullPlayerHeader.Visibility     = [System.Windows.Visibility]::Collapsed
    $fullProgressRow.Visibility      = [System.Windows.Visibility]::Collapsed
    $lyricsSection.Visibility        = [System.Windows.Visibility]::Collapsed
    $customizeDrawer.Visibility      = [System.Windows.Visibility]::Collapsed
    $autoHideBarContainer.Visibility = [System.Windows.Visibility]::Collapsed
    $microPillView.Visibility        = [System.Windows.Visibility]::Visible

    $window.Width = 348
    $window.UpdateLayout()
    Position-Window
    Update-CardClip

    $cubicOut = New-Object System.Windows.Media.Animation.CubicEase
    $cubicOut.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseOut
    $cardScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 1.10 1.0 220 $cubicOut))
    $cardScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 1.12 1.0 200 $cubicOut))

    if ($script:WasPlaying) { Start-Equalizer }
}

function Exit-MicroPill {
    if (-not $script:IsMicroMode) { return }
    $script:IsMicroMode = $false

    # Pre-set starting scale BEFORE revealing full layout so there is zero 1-frame snap/flash
    $animRoot.RenderTransformOrigin = [System.Windows.Point]::new(0.5, 0.0)
    $cardScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, $null)
    $cardScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, $null)
    $cardScale.ScaleX = 0.82
    $cardScale.ScaleY = 0.72

    $microPillView.Visibility    = [System.Windows.Visibility]::Collapsed
    $fullPlayerHeader.Visibility = [System.Windows.Visibility]::Visible
    $fullProgressRow.Visibility  = [System.Windows.Visibility]::Visible
    if (-not $script:Settings.IsPinned) { $autoHideBarContainer.Visibility = [System.Windows.Visibility]::Visible }

    # Pure in-memory width restore (zero disk I/O, zero button re-theming, zero API calls on hover!)
    $window.Width = Get-FullWidgetWidth
    $window.UpdateLayout()
    Position-Window
    Update-CardClip
    Render-ProgressFromTimeline
    Set-VolumeBarVisual $script:CurrentVolRatio ($script:CurrentVolRatio -le 0.005)

    $cubicOut = New-Object System.Windows.Media.Animation.CubicEase
    $cubicOut.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseOut
    $cardScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 0.82 1.0 240 $cubicOut))
    $cardScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 0.72 1.0 220 $cubicOut))
}

function Show-Widget([switch]$KeepOpen, [int]$DurationMs = 0) {
    if ($script:IsMicroMode) { Exit-MicroPill }
    Position-Window
    $window.WindowState = [System.Windows.WindowState]::Normal
    $window.Visibility = [System.Windows.Visibility]::Visible
    if (-not $window.IsVisible) { $window.Show() }
    Position-Window
    $window.Topmost = $true

    $hwnd = (New-Object System.Windows.Interop.WindowInteropHelper($window)).Handle
    if ($hwnd -ne [IntPtr]::Zero) {
        Update-EffectiveClickThrough
        [Win32Overlay]::ShowWindow($hwnd, [Win32Overlay]::SW_SHOWNOACTIVATE) | Out-Null
        [Win32Overlay]::SetWindowPos($hwnd, [Win32Overlay]::HWND_TOPMOST, 0, 0, 0, 0,
            ([Win32Overlay]::SWP_NOMOVE -bor [Win32Overlay]::SWP_NOSIZE -bor [Win32Overlay]::SWP_NOACTIVATE -bor [Win32Overlay]::SWP_SHOWWINDOW)) | Out-Null
    }

    if (-not $script:IsCardShown) {
        $script:IsCardShown = $true
        if ($script:WasPlaying) { Start-Equalizer }
        Sync-SpotifyTimeline (Get-SpotifySession)
        Reset-CardTransforms

        $targetOp = [double]$script:Settings.CardOpacity
        $cubicOut = New-Object System.Windows.Media.Animation.CubicEase
        $cubicOut.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseOut

        switch ($script:Settings.AnimationStyle) {
            'DropDown' {
                $backOut = New-Object System.Windows.Media.Animation.BackEase
                $backOut.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseOut
                $backOut.Amplitude = 0.35
                $animRoot.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 0.0 $targetOp 280 $cubicOut))
                $cardTranslate.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim -58.0 0.0 420 $backOut))
                $cardScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 0.94 1.0 360 $cubicOut))
                $cardScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 0.94 1.0 360 $cubicOut))
            }
            'SlideUp' {
                $animRoot.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 0.0 $targetOp 280 $cubicOut))
                $cardTranslate.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 28.0 0.0 340 $cubicOut))
            }
            'SlideRight' {
                $animRoot.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 0.0 $targetOp 260 $cubicOut))
                $cardTranslate.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, (New-EaseAnim 46.0 0.0 340 $cubicOut))
            }
            'PopBounce' {
                $backOut = New-Object System.Windows.Media.Animation.BackEase
                $backOut.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseOut
                $backOut.Amplitude = 0.58
                $animRoot.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 0.0 $targetOp 220 $cubicOut))
                $cardScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 0.80 1.0 380 $backOut))
                $cardScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 0.80 1.0 380 $backOut))
            }
            'SmoothFade' {
                $animRoot.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 0.0 $targetOp 380 $cubicOut))
                $cardScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 0.96 1.0 380 $cubicOut))
                $cardScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 0.96 1.0 380 $cubicOut))
            }
            'ZoomPop' {
                $animRoot.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 0.0 $targetOp 240 $cubicOut))
                $cardScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 1.12 1.0 320 $cubicOut))
                $cardScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 1.12 1.0 320 $cubicOut))
            }
        }
    } else {
        $animRoot.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null)
        $animRoot.Opacity = [double]$script:Settings.CardOpacity
    }

    if (-not $KeepOpen -and -not $script:Settings.IsPinned -and -not $script:IsCustomizing) {
        $ms = if ($DurationMs -gt 0) { $DurationMs } else { $script:AutoHideMs }
        Start-AutoHideBar $ms
    } else {
        Pause-AutoHideBar
    }
}

function Hide-Widget {
    Pause-AutoHideBar
    if (-not $script:IsCardShown -or -not $window.IsVisible) { return }
    $script:IsCardShown = $false
    $script:IsCustomizing = $false
    $customizeDrawer.Visibility = [System.Windows.Visibility]::Collapsed

    $cubicIn = New-Object System.Windows.Media.Animation.CubicEase
    $cubicIn.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseIn

    $fadeOut = New-EaseAnim $animRoot.Opacity 0.0 240 $cubicIn
    $fadeOut.Add_Completed({
        if (-not $script:IsCardShown -and $window.IsVisible) {
            Stop-Equalizer
            $window.Hide()
        }
    })
    $animRoot.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $fadeOut)

    switch ($script:Settings.AnimationStyle) {
        'DropDown'   { $cardTranslate.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 0.0 -52.0 260 $cubicIn)) }
        'SlideUp'    { $cardTranslate.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 0.0 22.0 240 $cubicIn)) }
        'SlideRight' { $cardTranslate.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, (New-EaseAnim 0.0 40.0 240 $cubicIn)) }
        'PopBounce'  {
            $cardScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 1.0 0.86 220 $cubicIn))
            $cardScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 1.0 0.86 220 $cubicIn))
        }
        'ZoomPop' {
            $cardScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 1.0 1.08 220 $cubicIn))
            $cardScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 1.0 1.08 220 $cubicIn))
        }
        default {
            $cardScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 1.0 0.96 240 $cubicIn))
            $cardScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 1.0 0.96 240 $cubicIn))
        }
    }
}

$script:HideTimer.Add_Tick({
    $script:HideTimer.Stop()
    if (-not $script:Settings.IsPinned -and -not $script:IsHovering -and -not $script:IsCustomizing) {
        if ($script:Settings.DynamicIsland) { Enter-MicroPill }
        else { Hide-Widget }
    }
})

function Apply-AccentColor([string]$Choice) {
    $script:Settings.AccentColor = $Choice
    Save-Settings

    $resolved = if ($Choice -eq 'Auto') { $script:AlbumAccentHex } else { $Choice }
    $script:ActiveAccentHex = $resolved

    $brush = New-HexBrush $resolved
    $playPauseBtn.Background = $brush
    $progGrad1.Color         = Convert-HexToColor $resolved 255
    $progGrad2.Color         = [System.Windows.Media.Color]::FromArgb(255, [byte][Math]::Min(255, (Convert-HexToColor $resolved).R + 95), [byte][Math]::Min(255, (Convert-HexToColor $resolved).G + 95), [byte][Math]::Min(255, (Convert-HexToColor $resolved).B + 95))
    $progressDotHalo.Fill    = New-HexBrush $resolved 82
    $progressDotCore.Stroke  = $brush
    $lyricAccentBar.Background = $brush
    $autoHideFill.Background   = $brush
    $heartFilled.Fill          = $brush
    $repeatOneBadge.Foreground = $brush
    $volumeFill.Background     = $brush
    $volumeDot.Stroke        = $brush
    $opacityFill.Background  = $brush
    $opacityDot.Stroke       = $brush
    $hideDelayFill.Background = $brush
    $hideDelayDot.Stroke     = $brush
    $tintFill.Background     = $brush
    $tintDot.Stroke          = $brush
    if ($bassScaleFill) { $bassScaleFill.Background = $brush; $bassScaleDot.Stroke = $brush }
    $transparentSliderBox.BorderBrush = New-HexBrush $resolved 170
    $transparentSliderBox.Background  = New-HexBrush $resolved 38

    $rimStop1.Color        = Convert-HexToColor $resolved 215
    $rimStop3.Color        = Convert-HexToColor $resolved 145
    $cornerGlowStart.Color = Convert-HexToColor $resolved 76
    $cornerGlowEnd.Color   = Convert-HexToColor $resolved 0
    $artGlowStart.Color    = Convert-HexToColor $resolved 125
    $artGlowEnd.Color      = Convert-HexToColor $resolved 0

    $specBrush = New-Object System.Windows.Media.LinearGradientBrush
    $specBrush.StartPoint = [System.Windows.Point]::new(0, 1); $specBrush.EndPoint = [System.Windows.Point]::new(0, 0)
    $specBrush.GradientStops.Add((New-Object System.Windows.Media.GradientStop((Convert-HexToColor $resolved 255), 0.0)))
    $specBrush.GradientStops.Add((New-Object System.Windows.Media.GradientStop($progGrad2.Color, 1.0)))
    foreach ($bar in $eqBars)    { $bar.Background = $specBrush }
    foreach ($bar in $microBars) { $bar.Background = $specBrush }
    if ($subLyricGlowBar) { $subLyricGlowBar.Background = $specBrush }
    if ($script:TooltipTitleBlocks) {
        foreach ($tb in $script:TooltipTitleBlocks) { $tb.Foreground = $brush }
    }

    if ($script:Settings.IsPinned) { $pinBtn.Foreground = $brush }
    if ($script:IsCustomizing)     { $customizeBtn.Foreground = $brush }

    foreach ($k in $script:SwatchButtons.Keys) {
        $script:SwatchButtons[$k].BorderBrush = if ($k -eq $Choice) { [System.Windows.Media.Brushes]::White } else { [System.Windows.Media.Brushes]::Transparent }
    }
    if ($accentHexBox -and -not $accentHexBox.IsFocused) { $accentHexBox.Text = $resolved }
    if ($script:Settings.TextColor -eq 'Auto') { Apply-TextColor 'Auto' }
    Update-PillHighlights
    if ($script:NotifyIcon) { $script:NotifyIcon.Icon = New-TrayIcon $resolved }
}

function Apply-TextColor([string]$Choice) {
    $script:Settings.TextColor = $Choice
    Save-Settings

    $resolved = if ($Choice -eq 'Auto') { $script:ActiveAccentHex } else { $Choice }
    $lyricLine1.Foreground     = New-HexBrush $resolved 255
    $lyricLine2.Foreground     = New-HexBrush $resolved 175
    $subLine1.Foreground       = New-HexBrush $resolved 255
    $subLine2.Foreground       = New-HexBrush $resolved 180
    foreach ($item in $script:CurrentWordItems) {
        if ($script:Settings.LyricVisualMode -ne 'WordFX' -or -not $item.FxType) {
            $item.CardTb.Foreground = New-HexBrush $resolved 255
            $item.SubTb.Foreground  = New-HexBrush $resolved 255
        }
    }

    foreach ($k in $script:TextSwatchButtons.Keys) {
        $script:TextSwatchButtons[$k].BorderBrush = if ($k -eq $Choice) { [System.Windows.Media.Brushes]::White } else { [System.Windows.Media.Brushes]::Transparent }
    }
    if ($textHexBox -and -not $textHexBox.IsFocused) { $textHexBox.Text = $resolved }
}

function Apply-CardTheme([string]$ThemeName) {
    $script:Settings.CardTheme = $ThemeName
    Save-Settings

    # Zero-shader lightweight rendering (no heavy per-element DropShadowEffect passes during gameplay)
    foreach ($el in @($titleText, $artistText, $lyricLine1, $lyricLine2, $elapsedTimeText, $totalTimeText, $volumePercentText, $artFrame, $playPauseBtn, $progressHitArea, $volumeHitArea)) {
        $el.Effect = $null
    }

    $tint = [double]$script:Settings.TransparentTint
    $tintAlpha = [byte][Math]::Max(1, [int][Math]::Round($tint * 255))
    $rimAlpha  = [byte][Math]::Min(110, [int][Math]::Round($tint * 120))
    $transparentSliderBox.Visibility = [System.Windows.Visibility]::Visible
    Update-TintVisual

    if ($ThemeName -eq 'Transparent') {
        $outerFrameBorder.BorderBrush = [System.Windows.Media.Brushes]::Transparent
        $cardBorder.Background        = New-HexBrush '#0A0A0E' $tintAlpha
        $cardBorder.BorderBrush       = if ($rimAlpha -gt 5) { New-HexBrush '#FFFFFF' $rimAlpha } else { [System.Windows.Media.Brushes]::Transparent }
        $backdropClip.Visibility      = [System.Windows.Visibility]::Collapsed
        $glassSheen.Visibility        = [System.Windows.Visibility]::Collapsed
        $artGlowHalo.Visibility       = [System.Windows.Visibility]::Collapsed
        $lyricsSection.Background     = [System.Windows.Media.Brushes]::Transparent
        $lyricsSection.BorderBrush    = if ($rimAlpha -gt 12) { New-HexBrush '#FFFFFF' ([byte]([Math]::Min(45, $rimAlpha))) } else { [System.Windows.Media.Brushes]::Transparent }
        $customizeDrawer.Background   = New-HexBrush '#0E0E12' 232
        $customizeDrawer.CornerRadius = [System.Windows.CornerRadius]::new(14)

        # Highlight essential interactive elements with crisp dark halos & bold outlines
        $artFrame.BorderBrush         = New-HexBrush '#FFFFFF' 155
        $artFrame.BorderThickness     = [System.Windows.Thickness]::new(1.5)
        $progressTrackBg.Background   = New-HexBrush '#0A0A0E' 165
        $progressTrackBg.BorderBrush  = New-HexBrush '#FFFFFF' 95
        $progressTrackBg.BorderThickness = [System.Windows.Thickness]::new(1)
        $volumeTrackBg.Background     = New-HexBrush '#0A0A0E' 165
        $volumeTrackBg.BorderBrush    = New-HexBrush '#FFFFFF' 95
        $volumeTrackBg.BorderThickness = [System.Windows.Thickness]::new(1)

        $haloBg = New-HexBrush '#0A0A0E' 140
        foreach ($b in @($prevBtn, $nextBtn, $muteBtn, $customizeBtn, $pinBtn, $closeBtn)) {
            $b.Background = $haloBg
        }
        $quickActions.Opacity    = 0.9
        $volumeContainer.Opacity = 0.95

        Update-PillHighlights
        Position-Window
        return
    }

    # Restore normal subtle styling for non-transparent themes (all respect BG Tint!)
    $artFrame.BorderBrush         = New-HexBrush '#FFFFFF' 95
    $artFrame.BorderThickness     = [System.Windows.Thickness]::new(1.5)
    $progressTrackBg.Background   = New-HexBrush '#FFFFFF' 52
    $progressTrackBg.BorderBrush  = [System.Windows.Media.Brushes]::Transparent
    $progressTrackBg.BorderThickness = [System.Windows.Thickness]::new(0)
    $volumeTrackBg.Background     = New-HexBrush '#FFFFFF' 54
    $volumeTrackBg.BorderBrush    = [System.Windows.Media.Brushes]::Transparent
    $volumeTrackBg.BorderThickness = [System.Windows.Thickness]::new(0)
    foreach ($b in @($prevBtn, $nextBtn, $muteBtn, $customizeBtn, $pinBtn, $closeBtn)) {
        $b.Background = [System.Windows.Media.Brushes]::Transparent
    }
    $quickActions.Opacity    = if ($script:IsHovering) { 1.0 } else { 0.35 }
    $volumeContainer.Opacity = if ($script:IsHovering) { 1.0 } else { 0.72 }

    $outerFrameBorder.BorderBrush = New-HexBrush '#000000' ([byte][Math]::Round($tint * 64))
    $glassSheen.Visibility        = if ($tint -gt 0.12) { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
    $glassSheen.Opacity           = $tint
    $artGlowHalo.Visibility       = [System.Windows.Visibility]::Visible
    $cardBorder.BorderBrush       = $cardRimBrush
    $lyricsSection.Background     = New-HexBrush '#000000' ([byte][Math]::Round($tint * 28))
    $lyricsSection.BorderBrush    = New-HexBrush '#FFFFFF' ([byte][Math]::Round($tint * 24))
    $customizeDrawer.Background   = New-HexBrush '#0C0C10' 205
    $customizeDrawer.CornerRadius = [System.Windows.CornerRadius]::new(0, 0, 20, 20)

    if ($ThemeName -eq 'AlbumBlur') {
        $backdropClip.Visibility = [System.Windows.Visibility]::Visible
        $backdropClip.Opacity    = $tint
        $cardBorder.Background   = New-HexBrush '#121216' $tintAlpha
        Update-PillHighlights
        return
    }

    $backdropClip.Visibility = [System.Windows.Visibility]::Collapsed
    $grad = New-Object System.Windows.Media.LinearGradientBrush
    $grad.StartPoint = [System.Windows.Point]::new(0, 0)
    $grad.EndPoint   = [System.Windows.Point]::new(1, 1)

    switch ($ThemeName) {
        'Glass' {
            $a = [byte][Math]::Max(1, [int][Math]::Round($tint * 200))
            $grad.GradientStops.Add((New-Object System.Windows.Media.GradientStop((Convert-HexToColor '#1A1C24' $a), 0.0)))
            $grad.GradientStops.Add((New-Object System.Windows.Media.GradientStop((Convert-HexToColor '#262936' $a), 1.0)))
            $cardBorder.BorderBrush = New-HexBrush '#FFFFFF' ([byte][Math]::Max(20, [int][Math]::Round($tint * 80)))
        }
        'Dark' {
            $grad.GradientStops.Add((New-Object System.Windows.Media.GradientStop((Convert-HexToColor '#141418' $tintAlpha), 0.0)))
            $grad.GradientStops.Add((New-Object System.Windows.Media.GradientStop((Convert-HexToColor '#1E1F25' $tintAlpha), 1.0)))
        }
        'PitchBlack' {
            $grad.GradientStops.Add((New-Object System.Windows.Media.GradientStop((Convert-HexToColor '#050506' $tintAlpha), 0.0)))
            $grad.GradientStops.Add((New-Object System.Windows.Media.GradientStop((Convert-HexToColor '#0C0C0E' $tintAlpha), 1.0)))
        }
    }
    $cardBorder.Background = $grad
    Update-PillHighlights
}

function Update-PillHighlights {
    $accentBg     = New-HexBrush $script:ActiveAccentHex 58
    $accentBorder = New-HexBrush $script:ActiveAccentHex 225
    $idleBg       = New-HexBrush '#FFFFFF' 22
    $idleBorder   = New-HexBrush '#FFFFFF' 34

    foreach ($k in $script:AnimPillButtons.Keys) {
        $active = ($k -eq $script:Settings.AnimationStyle)
        $script:AnimPillButtons[$k].Background  = if ($active) { $accentBg } else { $idleBg }
        $script:AnimPillButtons[$k].BorderBrush = if ($active) { $accentBorder } else { $idleBorder }
        $script:AnimPillButtons[$k].Foreground  = if ($active) { [System.Windows.Media.Brushes]::White } else { New-HexBrush '#D8D8E2' }
    }
    foreach ($k in $script:ThemePillButtons.Keys) {
        $active = ($k -eq $script:Settings.CardTheme)
        $script:ThemePillButtons[$k].Background  = if ($active) { $accentBg } else { $idleBg }
        $script:ThemePillButtons[$k].BorderBrush = if ($active) { $accentBorder } else { $idleBorder }
        $script:ThemePillButtons[$k].Foreground  = if ($active) { [System.Windows.Media.Brushes]::White } else { New-HexBrush '#D8D8E2' }
    }
    foreach ($k in $script:FontPillButtons.Keys) {
        $active = ($k -eq $script:Settings.FontFamily)
        $script:FontPillButtons[$k].Background  = if ($active) { $accentBg } else { $idleBg }
        $script:FontPillButtons[$k].BorderBrush = if ($active) { $accentBorder } else { $idleBorder }
        $script:FontPillButtons[$k].Foreground  = if ($active) { [System.Windows.Media.Brushes]::White } else { New-HexBrush '#D8D8E2' }
    }
    foreach ($k in $script:SizePillButtons.Keys) {
        $active = ($k -eq $script:Settings.WidgetSize)
        $script:SizePillButtons[$k].Background  = if ($active) { $accentBg } else { $idleBg }
        $script:SizePillButtons[$k].BorderBrush = if ($active) { $accentBorder } else { $idleBorder }
        $script:SizePillButtons[$k].Foreground  = if ($active) { [System.Windows.Media.Brushes]::White } else { New-HexBrush '#D8D8E2' }
    }
    foreach ($k in $script:CornerPillButtons.Keys) {
        $active = ($k -eq $script:Settings.CornerPosition)
        $script:CornerPillButtons[$k].Background  = if ($active) { $accentBg } else { $idleBg }
        $script:CornerPillButtons[$k].BorderBrush = if ($active) { $accentBorder } else { $idleBorder }
        $script:CornerPillButtons[$k].Foreground  = if ($active) { [System.Windows.Media.Brushes]::White } else { New-HexBrush '#D8D8E2' }
    }
    # Active tab segmented bar highlight
    $tabActiveBg = New-HexBrush $script:ActiveAccentHex 215
    $tabIdleBg   = [System.Windows.Media.Brushes]::Transparent
    $tabIdleFg   = New-HexBrush '#A8A8BC'
    foreach ($pair in @(@($tabLookBtn, 'Look'), @($tabLyricsBtn, 'Lyrics'), @($tabLayoutBtn, 'Layout'), @($tabFeaturesBtn, 'Features'))) {
        $btn = $pair[0]; $key = $pair[1]
        if ($btn) {
            $isAct = ($script:ActiveCustomizeTab -eq $key)
            $btn.Background = if ($isAct) { $tabActiveBg } else { $tabIdleBg }
            $btn.Foreground = if ($isAct) { [System.Windows.Media.Brushes]::White } else { $tabIdleFg }
        }
    }

    # Subtitle Bar Size 4-Way Segmented Bar (Small | Medium | Large | Cinema)
    foreach ($pair in @(@($subSizeSmallBtn, 'Small'), @($subSizeMedBtn, 'Medium'), @($subSizeLargeBtn, 'Large'), @($subSizeCinemaBtn, 'Cinema'))) {
        $btn = $pair[0]; $key = $pair[1]
        if ($btn) {
            $isAct = ($script:Settings.SubtitleSize -eq $key)
            $btn.Background = if ($isAct) { $tabActiveBg } else { $tabIdleBg }
            $btn.Foreground = if ($isAct) { [System.Windows.Media.Brushes]::White } else { $tabIdleFg }
        }
    }

    # FX Intensity 4-Way Segmented Bar (Low | Medium | High | Max)
    foreach ($pair in @(@($fxIntLowBtn, 'Low'), @($fxIntMedBtn, 'Medium'), @($fxIntHighBtn, 'High'), @($fxIntMaxBtn, 'Max'))) {
        $btn = $pair[0]; $key = $pair[1]
        if ($btn) {
            $isAct = ($script:Settings.FxIntensity -eq $key)
            $btn.Background = if ($isAct) { $tabActiveBg } else { $tabIdleBg }
            $btn.Foreground = if ($isAct) { [System.Windows.Media.Brushes]::White } else { $tabIdleFg }
        }
    }

    # Lyric Word Effects 3-Way Segmented Bar (WordFX | Spotlight | Classic)
    foreach ($pair in @(@($lyricWordFxBtn, 'WordFX'), @($lyricSpotBtn, 'Spotlight'), @($lyricClassicBtn, 'Classic'))) {
        $btn = $pair[0]; $key = $pair[1]
        if ($btn) {
            $isAct = ($script:Settings.LyricVisualMode -eq $key)
            $btn.Background = if ($isAct) { $tabActiveBg } else { $tabIdleBg }
            $btn.Foreground = if ($isAct) { [System.Windows.Media.Brushes]::White } else { $tabIdleFg }
        }
    }
    if ($lyricFxSubText) {
        $lyricFxSubText.Text = switch ($script:Settings.LyricVisualMode) {
            'WordFX'    { 'Highlights each word as it''s sung with custom color & motion FX on power words (fire, lightning, love, ice, stars, dark, hype).' }
            'Spotlight' { 'Clean Apple-Music-style word-by-word highlight & bounce using your chosen lyrics color.' }
            default     { 'Simple clean 2-line lyrics with a gentle fade between lines.' }
        }
    }

    # Modern Pill Toggle Switches (Dynamic Island, 2-Line Lyrics, Movie Subtitles)
    $switchOnBg  = New-HexBrush $script:ActiveAccentHex 255
    $switchOffBg = New-HexBrush '#FFFFFF' 46
    if ($islandSwitchTrack) {
        $active = $script:Settings.DynamicIsland
        $islandSwitchTrack.Background = if ($active) { $switchOnBg } else { $switchOffBg }
        $islandSwitchKnob.HorizontalAlignment = if ($active) { [System.Windows.HorizontalAlignment]::Right } else { [System.Windows.HorizontalAlignment]::Left }
    }
    if ($lyricsSwitchTrack) {
        $active = $script:Settings.ShowLyrics
        $lyricsSwitchTrack.Background = if ($active) { $switchOnBg } else { $switchOffBg }
        $lyricsSwitchKnob.HorizontalAlignment = if ($active) { [System.Windows.HorizontalAlignment]::Right } else { [System.Windows.HorizontalAlignment]::Left }
    }
    if ($subSwitchTrack) {
        $active = $script:Settings.SubtitleMode
        $subSwitchTrack.Background = if ($active) { $switchOnBg } else { $switchOffBg }
        $subSwitchKnob.HorizontalAlignment = if ($active) { [System.Windows.HorizontalAlignment]::Right } else { [System.Windows.HorizontalAlignment]::Left }
    }
    if ($screenFxSwitchTrack) {
        $active = $script:Settings.ScreenWordFx
        $screenFxSwitchTrack.Background = if ($active) { $switchOnBg } else { $switchOffBg }
        $screenFxSwitchKnob.HorizontalAlignment = if ($active) { [System.Windows.HorizontalAlignment]::Right } else { [System.Windows.HorizontalAlignment]::Left }
    }
    if ($drumFxSwitchTrack) {
        $active = $script:Settings.DrumHitFx
        $drumFxSwitchTrack.Background = if ($active) { $switchOnBg } else { $switchOffBg }
        $drumFxSwitchKnob.HorizontalAlignment = if ($active) { [System.Windows.HorizontalAlignment]::Right } else { [System.Windows.HorizontalAlignment]::Left }
    }
    if ($contextMoodSwitchTrack) {
        $active = $script:Settings.ContextMoodFx
        $contextMoodSwitchTrack.Background = if ($active) { $switchOnBg } else { $switchOffBg }
        $contextMoodSwitchKnob.HorizontalAlignment = if ($active) { [System.Windows.HorizontalAlignment]::Right } else { [System.Windows.HorizontalAlignment]::Left }
    }
    if ($contextMoodSubText) {
        if ($script:Settings.ContextMoodFx) {
            $mLabel = if ($script:SongMoodProfile -and $script:SongMoodProfile.Label) { $script:SongMoodProfile.Label } else { 'Chill' }
            $contextMoodSubText.Text = "Active vibe: $mLabel (adapts colors, speed & bass)"
        } else {
            $contextMoodSubText.Text = "Off — using standard accent & uniform FX pacing"
        }
    }

    # 3-Way Segmented Click-Through Selector (Off | Auto (Games) | Always)
    if ($clickOffBtn) {
        $mode = if ($script:Settings.ClickThrough) { 'Always' } elseif ($script:Settings.AutoClickThrough) { 'Auto' } else { 'Off' }
        foreach ($pair in @(@($clickOffBtn, 'Off'), @($clickAutoBtn, 'Auto'), @($clickAlwaysBtn, 'Always'))) {
            $b = $pair[0]; $k = $pair[1]
            $isAct = ($mode -eq $k)
            $b.Background = if ($isAct) { $tabActiveBg } else { $tabIdleBg }
            $b.Foreground = if ($isAct) { [System.Windows.Media.Brushes]::White } else { $tabIdleFg }
        }
        if ($clickModeBadge) {
            $clickModeBadge.Text = switch ($mode) { 'Always' { 'ALWAYS ON' }; 'Auto' { 'AUTO IN GAMES' }; default { 'OFF' } }
            $clickModeBadge.Foreground = if ($mode -eq 'Off') { New-HexBrush '#9A9AB0' } else { New-HexBrush $script:ActiveAccentHex 255 }
        }
        if ($clickModeSubText) {
            $clickModeSubText.Text = switch ($mode) {
                'Always' { 'Clicks always pass straight through. Toggle off from the System Tray.' }
                'Auto'   { 'Passes clicks through in fullscreen games; clickable in menus & desktop.' }
                default  { 'Always clickable normally, even over games.' }
            }
        }
    }

    if ($smoothInGameSwitchTrack) {
        $active = ($script:Settings.SmoothInGameFx -and -not $script:Settings.GameModeLowGpu)
        $smoothInGameSwitchTrack.Background = if ($active) { $switchOnBg } else { $switchOffBg }
        $smoothInGameSwitchKnob.HorizontalAlignment = if ($active) { [System.Windows.HorizontalAlignment]::Right } else { [System.Windows.HorizontalAlignment]::Left }
        if ($smoothInGameSubText) {
            $smoothInGameSubText.Text = if ($active) { 'Normal priority • Full 60 FPS lyrics & FX while gaming' } elseif ($script:Settings.GameModeLowGpu) { 'Paused while Low-GPU Gaming Mode is active' } else { 'Off • Widget pauses animations during fullscreen games' }
        }
    }
    if ($prioEcoBtn) {
        $effPrio = if ($script:Settings.GameModeLowGpu) { 'Eco' } else { $script:Settings.ResourcePriority }
        foreach ($pair in @(@($prioEcoBtn, 'Eco'), @($prioNormalBtn, 'Normal'), @($prioHighBtn, 'High'))) {
            $b = $pair[0]; $k = $pair[1]
            $isAct = ($effPrio -eq $k)
            $b.Background = if ($isAct) { $tabActiveBg } else { $tabIdleBg }
            $b.Foreground = if ($isAct) { [System.Windows.Media.Brushes]::White } else { $tabIdleFg }
        }
        if ($resourcePrioBadge) {
            $resourcePrioBadge.Text = switch ($effPrio) {
                'High'   { 'HIGH (BOOST)' }
                'Normal' { 'NORMAL' }
                default  { 'ECO (LOW)' }
            }
            $resourcePrioBadge.Foreground = if ($effPrio -eq 'Eco') { New-HexBrush '#8E8EA4' } else { New-HexBrush $script:ActiveAccentHex }
        }
    }
    if ($gameModeCard) {
        $active = $script:Settings.GameModeLowGpu
        $gameModeCard.BorderBrush = if ($active) { New-HexBrush $script:ActiveAccentHex 165 } else { New-HexBrush '#FFFFFF' 38 }
        $gameGrad1.Color          = if ($active) { Convert-HexToColor $script:ActiveAccentHex 56 } else { Convert-HexToColor '#FFFFFF' 16 }
        $gameIconBadge.Background = if ($active) { New-HexBrush $script:ActiveAccentHex 52 } else { New-HexBrush '#FFFFFF' 22 }
        $gameIconPath.Fill        = if ($active) { New-HexBrush $script:ActiveAccentHex 255 } else { New-HexBrush '#A0A0B0' 255 }
        $gameSwitchTrack.Background = if ($active) { New-HexBrush $script:ActiveAccentHex 255 } else { New-HexBrush '#FFFFFF' 45 }
        $gameSwitchKnob.HorizontalAlignment = if ($active) { [System.Windows.HorizontalAlignment]::Right } else { [System.Windows.HorizontalAlignment]::Left }
        $gameModeSubText.Text     = if ($active) { 'Active • Low-GPU • Zero Focus Steal' } else { 'Off • Full Halo Pulse Enabled' }
    }
    if ($spotifyApiPill) {
        $connected = (Get-Command Test-SpotifyApiConnected -ErrorAction SilentlyContinue) -and (Test-SpotifyApiConnected)
        $spotifyApiPill.Content     = if ($connected) { 'Disconnect' } else { 'Connect' }
        $spotifyApiPill.Background  = if ($connected) { $idleBg } else { $accentBg }
        $spotifyApiPill.BorderBrush = if ($connected) { $idleBorder } else { $accentBorder }
        $spotifyApiPill.Foreground  = [System.Windows.Media.Brushes]::White
        if ($spotifyStatusDot) { $spotifyStatusDot.Fill = if ($connected) { New-HexBrush $script:ActiveAccentHex 255 } else { New-HexBrush '#78788C' 255 } }
        if ($spotifyAccountTitle) { $spotifyAccountTitle.Text = if ($connected) { 'Spotify Connected' } else { 'Connect Spotify' } }
        if ($spotifyAccountSub)   { $spotifyAccountSub.Text   = if ($connected) { 'In-app volume, Likes, Shuffle & Repeat active' } else { 'One-time login for volume, Likes & controls' } }
    }
}

function Set-AnimationStyle([string]$StyleName, [switch]$Preview) {
    $script:Settings.AnimationStyle = $StyleName
    Save-Settings
    foreach ($k in $script:TrayAnimItems.Keys) { $script:TrayAnimItems[$k].Checked = ($k -eq $StyleName) }
    Update-PillHighlights
    if ($Preview) { $script:IsCardShown = $false; Show-Widget }
}

function Set-CornerPosition([string]$Corner) {
    $script:Settings.CornerPosition = $Corner
    $script:Settings.HasCustomPos = $false
    $script:Settings.CustomLeft = -1.0
    $script:Settings.CustomTop = -1.0
    Save-Settings
    Update-PillHighlights
    Position-Window
}

function Update-PinVisuals {
    if ($script:Settings.IsPinned) {
        $pinBtn.Foreground = New-HexBrush $script:ActiveAccentHex
        $pinBtn.ToolTip = 'Unpin from screen'
        $autoHideBarContainer.Visibility = [System.Windows.Visibility]::Collapsed
    } else {
        $pinBtn.Foreground = New-HexBrush '#FFFFFF' 204
        $pinBtn.ToolTip = 'Pin on screen'
        $autoHideBarContainer.Visibility = [System.Windows.Visibility]::Visible
    }
    if ($script:TrayPinItem) { $script:TrayPinItem.Checked = $script:Settings.IsPinned }
}

function Select-CustomizeTab([string]$TabName) {
    $script:ActiveCustomizeTab = $TabName
    $panelLook.Visibility     = if ($TabName -eq 'Look')     { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
    $panelLyrics.Visibility   = if ($TabName -eq 'Lyrics')   { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
    $panelLayout.Visibility   = if ($TabName -eq 'Layout')   { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
    $panelFeatures.Visibility = if ($TabName -eq 'Features') { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
    Update-PillHighlights
    $window.UpdateLayout()
    if ($TabName -eq 'Look')   { Update-TintVisual; Apply-CardOpacity $script:Settings.CardOpacity }
    if ($TabName -eq 'Lyrics') { Update-BassScaleVisual }
    if ($TabName -eq 'Layout') { Apply-HideDelay $script:Settings.AutoHideSeconds }
    Position-Window
}

$tabLookBtn.Add_Click({ Select-CustomizeTab 'Look' })
$tabLyricsBtn.Add_Click({ Select-CustomizeTab 'Lyrics' })
$tabLayoutBtn.Add_Click({ Select-CustomizeTab 'Layout' })
$tabFeaturesBtn.Add_Click({ Select-CustomizeTab 'Features' })

function Toggle-CustomizeDrawer {
    $script:IsCustomizing = -not $script:IsCustomizing
    if ($script:IsCustomizing) {
        $customizeDrawer.Visibility = [System.Windows.Visibility]::Visible
        $customizeBtn.Foreground = New-HexBrush $script:ActiveAccentHex
        Pause-AutoHideBar
        Update-EffectiveClickThrough
        Select-CustomizeTab $script:ActiveCustomizeTab
    } else {
        $customizeDrawer.Visibility = [System.Windows.Visibility]::Collapsed
        $customizeBtn.Foreground = New-HexBrush '#FFFFFF' 204
        Update-EffectiveClickThrough
        Position-Window
        if (-not $script:Settings.IsPinned -and -not $script:IsHovering) { Start-AutoHideBar $script:AutoHideMs }
    }
}

# Build Customizer Swatches (including Auto Album Color!)
$swatchStyle = $window.FindResource('SwatchBtn')
$autoBtn = New-Object System.Windows.Controls.Button
$autoBtn.Style = $swatchStyle
$autoGrad = New-Object System.Windows.Media.LinearGradientBrush
$autoGrad.StartPoint = [System.Windows.Point]::new(0, 0); $autoGrad.EndPoint = [System.Windows.Point]::new(1, 1)
$autoGrad.GradientStops.Add((New-Object System.Windows.Media.GradientStop((Convert-HexToColor '#1DB954'), 0.0)))
$autoGrad.GradientStops.Add((New-Object System.Windows.Media.GradientStop((Convert-HexToColor '#3B82F6'), 0.5)))
$autoGrad.GradientStops.Add((New-Object System.Windows.Media.GradientStop((Convert-HexToColor '#EC4899'), 1.0)))
$autoBtn.Background = $autoGrad
$autoBtn.ToolTip = 'Auto (Match Album Art)'
$autoBtn.Tag = 'Auto'
$autoBtn.Add_Click({ Apply-AccentColor 'Auto' })
$script:SwatchButtons['Auto'] = $autoBtn
$null = $swatchPanel.Children.Add($autoBtn)

foreach ($c in @(
    @{ Name = 'Spotify Green'; Hex = '#1DB954' },
    @{ Name = 'Electric Blue'; Hex = '#3B82F6' },
    @{ Name = 'Purple';        Hex = '#A855F7' },
    @{ Name = 'Rose Pink';     Hex = '#EC4899' },
    @{ Name = 'Sunset Orange'; Hex = '#F97316' },
    @{ Name = 'Cyan';          Hex = '#06B6D4' },
    @{ Name = 'Gold';          Hex = '#EAB308' },
    @{ Name = 'Crisp White';   Hex = '#FFFFFF' }
)) {
    $btn = New-Object System.Windows.Controls.Button
    $btn.Style = $swatchStyle
    $btn.Background = New-HexBrush $c.Hex
    $btn.ToolTip = $c.Name
    $btn.Tag = $c.Hex
    $btn.Add_Click({ param($s, $e); Apply-AccentColor ([string]$s.Tag) })
    $script:SwatchButtons[$c.Hex] = $btn
    $null = $swatchPanel.Children.Add($btn)
}

# Build Text Color Swatches (White, Auto-Accent, plus vibrant readable tints)
$textAutoBtn = New-Object System.Windows.Controls.Button
$textAutoBtn.Style = $swatchStyle
$textAutoBtn.Background = $autoGrad
$textAutoBtn.ToolTip = 'Auto (Match Accent)'
$textAutoBtn.Tag = 'Auto'
$textAutoBtn.Add_Click({ Apply-TextColor 'Auto' })
$script:TextSwatchButtons['Auto'] = $textAutoBtn
$null = $textSwatchPanel.Children.Add($textAutoBtn)

foreach ($c in @(
    @{ Name = 'Crisp White';   Hex = '#FFFFFF' },
    @{ Name = 'Spotify Green'; Hex = '#4ADE80' },
    @{ Name = 'Ice Cyan';      Hex = '#67E8F9' },
    @{ Name = 'Sky Blue';      Hex = '#93C5FD' },
    @{ Name = 'Lavender';      Hex = '#D8B4FE' },
    @{ Name = 'Soft Pink';     Hex = '#F9A8D4' },
    @{ Name = 'Warm Gold';     Hex = '#FDE047' },
    @{ Name = 'Peach Orange';  Hex = '#FDBA74' }
)) {
    $btn = New-Object System.Windows.Controls.Button
    $btn.Style = $swatchStyle
    $btn.Background = New-HexBrush $c.Hex
    $btn.ToolTip = "Lyrics: $($c.Name)"
    $btn.Tag = $c.Hex
    $btn.Add_Click({ param($s, $e); Apply-TextColor ([string]$s.Tag) })
    $script:TextSwatchButtons[$c.Hex] = $btn
    $null = $textSwatchPanel.Children.Add($btn)
}

$pillStyle = $window.FindResource('PillBtn')
foreach ($opt in @(
    @{ Key = 'AlbumBlur';   Label = 'Album Blur' },
    @{ Key = 'Glass';       Label = 'Glass' },
    @{ Key = 'Dark';        Label = 'Dark' },
    @{ Key = 'Transparent'; Label = 'Transparent' },
    @{ Key = 'PitchBlack';  Label = 'Pitch Black' }
)) {
    $btn = New-Object System.Windows.Controls.Button
    $btn.Style = $pillStyle; $btn.Content = $opt.Label; $btn.Tag = $opt.Key
    $btn.Add_Click({ param($s, $e); Apply-CardTheme ([string]$s.Tag) })
    $script:ThemePillButtons[$opt.Key] = $btn
    $null = $themePillPanel.Children.Add($btn)
}

function Apply-WidgetSize([string]$SizeName) {
    $script:Settings.WidgetSize = $SizeName
    Save-Settings
    switch ($SizeName) {
        'Compact' {
            $window.Width = 368
            $artSlot.Width = 56; $artSlot.Height = 56
            $artFrame.Width = 52; $artFrame.Height = 52
            $artGlowHalo.Width = 68; $artGlowHalo.Height = 68
            $prevBtn.Width = 26; $prevBtn.Height = 26
            $playPauseBtn.Width = 30; $playPauseBtn.Height = 30
            $nextBtn.Width = 26; $nextBtn.Height = 26
            $volumeContainer.Margin = [System.Windows.Thickness]::new(8, 0, 2, 0)
            $titleText.FontSize = 13.5; $artistText.FontSize = 11.5
            $lyricLine1.FontSize = 12; $lyricLine2.FontSize = 10.5
        }
        'Wide' {
            $window.Width = 508
            $artSlot.Width = 84; $artSlot.Height = 84
            $artFrame.Width = 80; $artFrame.Height = 80
            $artGlowHalo.Width = 98; $artGlowHalo.Height = 98
            $prevBtn.Width = 34; $prevBtn.Height = 34
            $playPauseBtn.Width = 40; $playPauseBtn.Height = 40
            $nextBtn.Width = 34; $nextBtn.Height = 34
            $volumeContainer.Margin = [System.Windows.Thickness]::new(16, 0, 2, 0)
            $titleText.FontSize = 16; $artistText.FontSize = 12.5
            $lyricLine1.FontSize = 14; $lyricLine2.FontSize = 12
        }
        default {
            $window.Width = 434
            $artSlot.Width = 72; $artSlot.Height = 72
            $artFrame.Width = 68; $artFrame.Height = 68
            $artGlowHalo.Width = 86; $artGlowHalo.Height = 86
            $prevBtn.Width = 30; $prevBtn.Height = 30
            $playPauseBtn.Width = 34; $playPauseBtn.Height = 34
            $nextBtn.Width = 30; $nextBtn.Height = 30
            $volumeContainer.Margin = [System.Windows.Thickness]::new(14, 0, 2, 0)
            $titleText.FontSize = 15; $artistText.FontSize = 12
            $lyricLine1.FontSize = 13.5; $lyricLine2.FontSize = 11.5
        }
    }
    Update-PillHighlights
    $window.UpdateLayout()
    Position-Window
    Render-ProgressFromTimeline
    Sync-SpotifyVolume
    Update-TintVisual
    Apply-CardOpacity $script:Settings.CardOpacity
}

function Apply-SubtitleSize([string]$SizeName) {
    $script:Settings.SubtitleSize = $SizeName
    Save-Settings
    switch ($SizeName) {
        'Small' {
            $subtitleWindow.Width      = 560
            $subContentPad.Padding     = [System.Windows.Thickness]::new(16, 8, 16, 9)
            $subLine1.FontSize         = 16;   $subLine1.MaxWidth     = 510
            $subLine2.FontSize         = 11.5; $subLine2.MaxWidth     = 490
            $subWordPanel.MaxWidth     = 510
            $subLyricBarTrack.Width    = 130
            $wordGap = 6
        }
        'Large' {
            $subtitleWindow.Width      = 960
            $subContentPad.Padding     = [System.Windows.Thickness]::new(28, 13, 28, 14)
            $subLine1.FontSize         = 28;   $subLine1.MaxWidth     = 890
            $subLine2.FontSize         = 17.5; $subLine2.MaxWidth     = 860
            $subWordPanel.MaxWidth     = 890
            $subLyricBarTrack.Width    = 230
            $wordGap = 10
        }
        'Cinema' {
            $subtitleWindow.Width      = 1180
            $subContentPad.Padding     = [System.Windows.Thickness]::new(34, 15, 34, 16)
            $subLine1.FontSize         = 34;   $subLine1.MaxWidth     = 1100
            $subLine2.FontSize         = 20;   $subLine2.MaxWidth     = 1060
            $subWordPanel.MaxWidth     = 1100
            $subLyricBarTrack.Width    = 280
            $wordGap = 12
        }
        default {
            $subtitleWindow.Width      = 780
            $subContentPad.Padding     = [System.Windows.Thickness]::new(24, 11, 24, 12)
            $subLine1.FontSize         = 22;   $subLine1.MaxWidth     = 720
            $subLine2.FontSize         = 14.5; $subLine2.MaxWidth     = 700
            $subWordPanel.MaxWidth     = 720
            $subLyricBarTrack.Width    = 180
            $wordGap = 8
        }
    }
    foreach ($item in $script:CurrentWordItems) {
        $item.SubTb.FontSize = $subLine1.FontSize
        $item.SubTb.Margin   = [System.Windows.Thickness]::new(0, 0, $wordGap, 0)
    }
    Update-PillHighlights
    Position-SubtitleWindow
}

$subSizeSmallBtn.Add_Click({ Apply-SubtitleSize 'Small' })
$subSizeMedBtn.Add_Click({ Apply-SubtitleSize 'Medium' })
$subSizeLargeBtn.Add_Click({ Apply-SubtitleSize 'Large' })
$subSizeCinemaBtn.Add_Click({ Apply-SubtitleSize 'Cinema' })

function Apply-WidgetFont([string]$FontName) {
    if ([string]::IsNullOrWhiteSpace($FontName)) { return }
    try {
        $ff = New-Object System.Windows.Media.FontFamily($FontName)
        $script:Settings.FontFamily = $FontName
        Save-Settings
        $window.FontFamily         = $ff
        $subtitleWindow.FontFamily = $ff
        foreach ($item in $script:CurrentWordItems) {
            if ($item -and $item.CardTb) { $item.CardTb.FontFamily = $ff }
            if ($item -and $item.SubTb)  { $item.SubTb.FontFamily  = $ff }
        }
        if ($fontHeaderText) { $fontHeaderText.Text = "FONT STYLE ($FontName)" }
        Update-PillHighlights
        Position-SubtitleWindow
    } catch {}
}

$browseFontBtn.Add_Click({
    $fd = New-Object System.Windows.Forms.FontDialog
    try {
        $fd.ShowEffects      = $false
        $fd.FontMustExist    = $true
        $fd.AllowVectorFonts = $false
        $fd.AllowScriptChange = $false
        try { $fd.Font = New-Object System.Drawing.Font($script:Settings.FontFamily, 12) } catch {}
        if ($fd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK -and $null -ne $fd.Font) {
            Apply-WidgetFont $fd.Font.Name
        }
    } catch {
        try {
            $logLine = "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] FontDialog error: $($_.Exception.Message)"
            Add-Content -Path (Join-Path $PSScriptRoot 'crash.log') -Value $logLine -ErrorAction SilentlyContinue
        } catch {}
    } finally {
        try { $fd.Dispose() } catch {}
    }
})

foreach ($opt in @(
    @{ Key = 'Segoe UI';          Label = 'Modern' },
    @{ Key = 'Bahnschrift';       Label = 'Gaming HUD' },
    @{ Key = 'Trebuchet MS';      Label = 'Smooth' },
    @{ Key = 'Candara';           Label = 'Sleek' },
    @{ Key = 'Corbel';            Label = 'Minimal' },
    @{ Key = 'Calibri';           Label = 'Soft Sans' },
    @{ Key = 'Verdana';           Label = 'Wide Crisp' },
    @{ Key = 'Georgia';           Label = 'Cinema' },
    @{ Key = 'Palatino Linotype'; Label = 'Classic' },
    @{ Key = 'Constantia';        Label = 'Editorial' },
    @{ Key = 'Cambria';           Label = 'Book' },
    @{ Key = 'Consolas';          Label = 'Cyber Mono' },
    @{ Key = 'Cascadia Code';     Label = 'Code' },
    @{ Key = 'Lucida Console';    Label = 'Terminal' },
    @{ Key = 'Impact';            Label = 'Bold Poster' },
    @{ Key = 'Segoe Script';      Label = 'Handwritten' },
    @{ Key = 'Gabriola';          Label = 'Artistic' },
    @{ Key = 'Ink Free';          Label = 'Sketch' }
)) {
    $btn = New-Object System.Windows.Controls.Button
    $btn.Style = $pillStyle; $btn.Content = $opt.Label; $btn.Tag = $opt.Key
    $btn.FontFamily = New-Object System.Windows.Media.FontFamily($opt.Key)
    $btn.Add_Click({ param($s, $e); Apply-WidgetFont ([string]$s.Tag) })
    $script:FontPillButtons[$opt.Key] = $btn
    $null = $fontPillPanel.Children.Add($btn)
}

foreach ($opt in @(
    @{ Key = 'Compact'; Label = 'Compact' },
    @{ Key = 'Medium';  Label = 'Medium' },
    @{ Key = 'Wide';    Label = 'Wide' }
)) {
    $btn = New-Object System.Windows.Controls.Button
    $btn.Style = $pillStyle; $btn.Content = $opt.Label; $btn.Tag = $opt.Key
    $btn.Add_Click({ param($s, $e); Apply-WidgetSize ([string]$s.Tag) })
    $script:SizePillButtons[$opt.Key] = $btn
    $null = $sizePillPanel.Children.Add($btn)
}

$animOptions = @(
    @{ Key = 'DropDown';   Label = 'Drop Down' },
    @{ Key = 'SlideUp';    Label = 'Slide Up' },
    @{ Key = 'SlideRight'; Label = 'Slide Right' },
    @{ Key = 'PopBounce';  Label = 'Pop & Bounce' },
    @{ Key = 'SmoothFade'; Label = 'Smooth Fade' },
    @{ Key = 'ZoomPop';    Label = 'Zoom Pop' }
)
foreach ($opt in $animOptions) {
    $btn = New-Object System.Windows.Controls.Button
    $btn.Style = $pillStyle; $btn.Content = $opt.Label; $btn.Tag = $opt.Key
    $btn.Add_Click({ param($s, $e); Set-AnimationStyle ([string]$s.Tag) -Preview })
    $script:AnimPillButtons[$opt.Key] = $btn
    $null = $animPillPanel.Children.Add($btn)
}

foreach ($opt in @(
    @{ Key = 'TopCenter';   Label = 'Top Center' },
    @{ Key = 'BottomRight'; Label = 'Bottom Right' },
    @{ Key = 'BottomLeft';  Label = 'Bottom Left' },
    @{ Key = 'TopRight';    Label = 'Top Right' },
    @{ Key = 'TopLeft';     Label = 'Top Left' }
)) {
    $btn = New-Object System.Windows.Controls.Button
    $btn.Style = $pillStyle; $btn.Content = $opt.Label; $btn.Tag = $opt.Key
    $btn.Add_Click({ param($s, $e); Set-CornerPosition ([string]$s.Tag) })
    $script:CornerPillButtons[$opt.Key] = $btn
    $null = $cornerPillPanel.Children.Add($btn)
}

# Synced 2-Line Lyrics Engine (LRCLIB, non-blocking)
$script:HttpClient = New-Object System.Net.Http.HttpClient
$script:HttpClient.Timeout = [TimeSpan]::FromSeconds(4)
$script:HttpClient.DefaultRequestHeaders.UserAgent.ParseAdd('SpotifyMiniPlayerWidget/2.0')

$script:LyricsCache        = @{}
$script:CurrentLyrics      = @()
$script:CurrentLyricsTrack = ''
$script:LastLyricIndex     = -99
$script:PendingLyricsTask  = $null
$script:PendingLyricsKey   = ''
$script:PendingLyricsStage = ''
$script:PendingLyricsQuery = ''

function Parse-LrcLyrics([string]$LrcText) {
    $lines = New-Object System.Collections.Generic.List[object]
    if ([string]::IsNullOrWhiteSpace($LrcText)) { return @() }
    foreach ($raw in ($LrcText -split "`r?`n")) {
        if ($raw -match '^\[(\d{1,2}):(\d{2})(?:\.(\d{1,3}))?\]\s*(.*)$') {
            $mins = [int]$Matches[1]; $secs = [int]$Matches[2]; $fracStr = $Matches[3]; $frac = 0.0
            if ($fracStr) {
                if ($fracStr.Length -eq 2) { $frac = [int]$fracStr / 100.0 }
                elseif ($fracStr.Length -eq 3) { $frac = [int]$fracStr / 1000.0 }
                else { $frac = [int]$fracStr / 10.0 }
            }
            $lineTime = ($mins * 60.0) + $secs + $frac
            $body = $Matches[4].Trim()
            # Parse Enhanced LRC word-level timestamps (<mm:ss.xx>) when present for true 1:1 word sync!
            $wordTimes = $null
            if ($body -match '<\d{1,2}:\d{2}(?:\.\d{1,3})?>') {
                $wtList = New-Object System.Collections.Generic.List[double]
                $curT = $lineTime
                $tokens = [regex]::Split($body, '(<\d{1,2}:\d{2}(?:\.\d{1,3})?>)')
                foreach ($tok in $tokens) {
                    if ($tok -match '^<(\d{1,2}):(\d{2})(?:\.(\d{1,3}))?>$') {
                        $wm = [int]$Matches[1]; $ws = [int]$Matches[2]; $wfStr = $Matches[3]; $wf = 0.0
                        if ($wfStr) {
                            if ($wfStr.Length -eq 2) { $wf = [int]$wfStr / 100.0 }
                            elseif ($wfStr.Length -eq 3) { $wf = [int]$wfStr / 1000.0 }
                            else { $wf = [int]$wfStr / 10.0 }
                        }
                        $curT = ($wm * 60.0) + $ws + $wf
                    } else {
                        foreach ($w in ($tok.Trim() -split '\s+' | Where-Object { $_ -ne '' })) {
                            $wtList.Add($curT)
                        }
                    }
                }
                if ($wtList.Count -gt 0) { $wordTimes = $wtList.ToArray() }
                $body = ($body -replace '<\d{1,2}:\d{2}(?:\.\d{1,3})?>', ' ' -replace '\s+', ' ').Trim()
            }
            if ($body -ne '') {
                $lines.Add([pscustomobject]@{ TimeSec = $lineTime; Text = $body; WordTimes = $wordTimes })
            }
        }
    }
    return ($lines | Sort-Object TimeSec)
}

$script:LyricsStatus       = 'idle'   # idle | loading | ready | none

function Update-LyricsVisibility {
    if ($script:IsMicroMode -or $script:Settings.SubtitleMode -or $script:Settings.DynamicIsland) {
        if ($lyricsSection.Visibility -ne [System.Windows.Visibility]::Collapsed) {
            $lyricsSection.Visibility = [System.Windows.Visibility]::Collapsed
            Position-Window
        }
        Update-SubtitleWindowVisibility
        return
    }
    $shouldShow = ($script:Settings.ShowLyrics -and $script:CurrentLyricsTrack -ne '')
    $targetVis = if ($shouldShow) { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
    if ($lyricsSection.Visibility -ne $targetVis) {
        $lyricsSection.Visibility = $targetVis
        Position-Window
    }
    Update-SubtitleWindowVisibility
}

function Parse-YrcLyrics([string]$YrcText) {
    $lines = New-Object System.Collections.Generic.List[object]
    if ([string]::IsNullOrWhiteSpace($YrcText)) { return @() }
    foreach ($raw in ($YrcText -split "`r?`n")) {
        if ($raw -match '^\[(\d+),(\d+)\](.*)$') {
            $lineStartSec = ([double]$Matches[1]) / 1000.0
            $lineDurSec   = ([double]$Matches[2]) / 1000.0
            $body = $Matches[3]
            if ([string]::IsNullOrWhiteSpace($body)) { continue }

            # Parse exact per-word/syllable timestamps: (startMs,durMs,0)token
            $mList = [regex]::Matches($body, '\((\d+),(\d+),\d+\)([^\(]*)')
            if ($mList.Count -eq 0) { continue }

            $wordList = New-Object System.Collections.Generic.List[string]
            $timeList = New-Object System.Collections.Generic.List[double]
            $curWord = ''; $curStart = -1.0
            foreach ($m in $mList) {
                $wStart = ([double]$m.Groups[1].Value) / 1000.0
                $seg    = $m.Groups[3].Value
                if ([string]::IsNullOrEmpty($seg)) { continue }
                # If segment has leading space, flush any accumulated word first
                if ($seg.StartsWith(' ') -and $curWord -ne '') {
                    $wordList.Add($curWord); $timeList.Add($curStart)
                    $curWord = ''; $curStart = -1.0
                }
                $endsWithSpace = $seg.EndsWith(' ')
                $trimmed = $seg.Trim()
                if ($trimmed -ne '') {
                    if ($curWord -eq '') { $curStart = $wStart }
                    $curWord += $trimmed
                }
                if ($endsWithSpace -and $curWord -ne '') {
                    $wordList.Add($curWord); $timeList.Add($curStart)
                    $curWord = ''; $curStart = -1.0
                }
            }
            if ($curWord -ne '') { $wordList.Add($curWord); $timeList.Add($curStart) }
            if ($wordList.Count -eq 0) { continue }

            $fullText = ($wordList -join ' ').Trim()
            # Skip non-lyric credit headers (e.g. composer/lyricist lines at 0-3s)
            if ($fullText -match '(?i)^(\s*(作词|作曲|编曲|制作人|混音|母带|lyricist|composer|written by|produced by)\s*[:：]|by\s*:)') { continue }
            $lines.Add([pscustomobject]@{
                TimeSec   = $lineStartSec
                EndSec    = ($lineStartSec + [Math]::Max(0.4, $lineDurSec))
                Text      = $fullText
                WordTimes = $timeList.ToArray()
            })
        }
    }
    return @($lines | Sort-Object TimeSec)
}

$script:PendingLrcGetUrl = ''

function Start-AsyncYrcSearch([string]$SearchText) {
    try {
        $req = New-Object System.Net.Http.HttpRequestMessage([System.Net.Http.HttpMethod]::Post, 'https://music.163.com/api/cloudsearch/pc')
        $req.Headers.TryAddWithoutValidation('Referer', 'https://music.163.com/') | Out-Null
        $form = New-Object 'System.Collections.Generic.Dictionary[string,string]'
        $form['s'] = $SearchText; $form['type'] = '1'; $form['limit'] = '10'
        $req.Content = New-Object System.Net.Http.FormUrlEncodedContent($form)
        return $script:HttpClient.SendAsync($req)
    } catch { return $null }
}

function Start-AsyncYrcFetch([long]$SongId) {
    try {
        $req = New-Object System.Net.Http.HttpRequestMessage([System.Net.Http.HttpMethod]::Get, "https://music.163.com/api/song/lyric?id=$SongId&lv=1&yv=1&tv=-1")
        $req.Headers.TryAddWithoutValidation('Referer', 'https://music.163.com/') | Out-Null
        return $script:HttpClient.SendAsync($req)
    } catch { return $null }
}

function Request-LyricsForTrack([string]$Title, [string]$Artist, [string]$TrackKey, [string]$Album = '') {
    if ((-not $script:Settings.ShowLyrics -and -not $script:Settings.SubtitleMode) -or [string]::IsNullOrWhiteSpace($Title)) { return }
    if ($TrackKey -eq $script:CurrentLyricsTrack) { return }
    $script:CurrentLyricsTrack = $TrackKey
    $script:LastLyricIndex = -99
    $script:AutoTrackOffsetSec = 0.0
    $script:QuietFrameCount = 0
    $script:AudioLineProg = 0.0

    if ($script:LyricsCache.ContainsKey($TrackKey)) {
        $script:CurrentLyrics = $script:LyricsCache[$TrackKey]
        $script:LyricsStatus = if ($script:CurrentLyrics.Count -gt 0) { 'ready' } else { 'none' }
        Analyze-SongContext $script:CurrentLyrics $Title $Artist
        if ($script:LyricsStatus -eq 'none') {
            $lyricLine1.Text = [char]0x266A + '  No lyrics available for this track'
            $lyricLine2.Text = ''
        }
        Update-LyricsVisibility
        return
    }
    $script:CurrentLyrics = @()
    $script:FallbackUncensoredYrc = @()
    $script:LyricsStatus = 'loading'
    $lyricLine1.Text = [char]0x266A + '  Searching lyrics...'
    $lyricLine2.Text = ''
    Update-LyricsVisibility

    $primaryArtist = ($Artist -split ',')[0].Trim()
    # Keep remix/version tags intact on exact lookup (e.g. "If I Lose Myself - Alesso vs OneRepublic")!
    $exactTitle = ($Title -replace '\s*\((?:feat\.|ft\.|with)[^)]*\)', '').Trim()
    if (-not $exactTitle) { $exactTitle = $Title }
    $cleanTitle = ($Title -replace '\s*\((?:feat\.|ft\.|with|remaster|radio edit|video mix)[^)]*\)', '' -replace '\s*-\s*(?:remaster|radio edit|single version).*$', '').Trim()
    if (-not $cleanTitle) { $cleanTitle = $Title }

    $durParam   = if ($script:TrackDuration.TotalSeconds -gt 5) { "&duration=$([int][Math]::Round($script:TrackDuration.TotalSeconds))" } else { '' }
    $albumParam = if (-not [string]::IsNullOrWhiteSpace($Album)) { "&album_name=$([Uri]::EscapeDataString($Album))" } else { '' }
    $script:PendingLrcGetUrl = "https://lrclib.net/api/get?artist_name=$([Uri]::EscapeDataString($primaryArtist))&track_name=$([Uri]::EscapeDataString($exactTitle))$albumParam$durParam"
    $script:PendingLyricsKey   = $TrackKey
    $script:PendingLyricsQuery = "$primaryArtist $cleanTitle"

    # Stage 1: Try NetEase YRC first for true 1:1 millisecond word-by-word synced lyrics (fallback to LRCLIB if no duration match)
    $yrcQuery = "$exactTitle $primaryArtist"
    $script:PendingLyricsStage = 'yrc_search'
    $script:PendingLyricsTask  = Start-AsyncYrcSearch $yrcQuery
    if ($null -eq $script:PendingLyricsTask) {
        $script:PendingLyricsStage = 'get'
        try { $script:PendingLyricsTask = $script:HttpClient.GetStringAsync($script:PendingLrcGetUrl) } catch { $script:PendingLyricsTask = $null }
    }
}

function Test-HasCensoredLyrics($Lines) {
    foreach ($ln in @($Lines)) {
        if ($ln -and $ln.Text -and ($ln.Text -match '\*')) { return $true }
    }
    return $false
}

function Unmask-CensoredWord([string]$Token, [string]$PrevWord = '', [string]$NextWord = '') {
    if ($Token -notmatch '\*') { return $Token }
    if ($Token -notmatch '^([^a-zA-Z\*]*)([a-zA-Z\*]+)([^a-zA-Z\*]*)$') { return $Token }
    $lead = $Matches[1]; $core = $Matches[2]; $trail = $Matches[3]
    $isCap = ($core.Length -gt 0 -and [char]::IsUpper($core[0]))
    $low = $core.ToLowerInvariant()
    $pLow = ($PrevWord -replace '[^a-zA-Z'']', '').ToLowerInvariant()
    $nLow = ($NextWord -replace '[^a-zA-Z'']', '').ToLowerInvariant()

    $restored = $null
    # 1) Partially masked words (e.g. f**k, ****ing, w**ker, b***s, c***s, sh*t, b***h, m*****f***er)
    if ($low -match '^f\*+k$')                { $restored = 'fuck' }
    elseif ($low -match '^f\*+ks$')           { $restored = 'fucks' }
    elseif ($low -match '^(f\*+k?|\*{4})ed$') { $restored = 'fucked' }
    elseif ($low -match '^(f\*+k?|\*{4})ing$'){ $restored = 'fucking' }
    elseif ($low -match '^(f\*+k?|\*{4})in$') { $restored = 'fuckin' }
    elseif ($low -match '^(f\*+k?|\*{4})er$') { $restored = 'fucker' }
    elseif ($low -match '^(f\*+k?|\*{4})ers$'){ $restored = 'fuckers' }
    elseif ($low -match '^m\*+f\*+er$')       { $restored = 'motherfucker' }
    elseif ($low -match '^m\*+f\*+ers$')      { $restored = 'motherfuckers' }
    elseif ($low -match '^m\*+f\*+ing$')      { $restored = 'motherfucking' }
    elseif ($low -match '^s[h\*]\*+t$')       { $restored = 'shit' }
    elseif ($low -match '^s[h\*]\*+ts$')      { $restored = 'shits' }
    elseif ($low -match '^s[h\*]\*+ty$')      { $restored = 'shitty' }
    elseif ($low -match '^b\*+ch$')           { $restored = 'bitch' }
    elseif ($low -match '^b\*+ches$')         { $restored = 'bitches' }
    elseif ($low -match '^b\*+s\*+t$')        { $restored = 'bullshit' }
    elseif ($low -match '^b\*+tard$')         { $restored = 'bastard' }
    elseif ($low -match '^b\*{3}s$')          { $restored = 'balls' }
    elseif ($low -match '^w\*{2}ker$')        { $restored = 'wanker' }
    elseif ($low -match '^w\*{2}kers$')       { $restored = 'wankers' }
    elseif ($low -match '^w\*{2}k$')          { $restored = 'wank' }
    elseif ($low -match '^c\*{3}s$')          { $restored = 'cunts' }
    elseif ($low -match '^c\*+t$' -and $low.Length -eq 4) { $restored = 'cunt' }
    elseif ($low -match '^a\*+$' -and $low.Length -eq 3)  { $restored = 'ass' }
    elseif ($low -match '^a\*+hole$')         { $restored = 'asshole' }
    elseif ($low -match '^a\*+holes$')        { $restored = 'assholes' }
    elseif ($low -match '^d\*+n$')            { $restored = 'damn' }
    elseif ($low -match '^g\*+d\*+n$')        { $restored = 'goddamn' }
    elseif ($low -match '^h\*+l$' -and $low.Length -eq 4) { $restored = 'hell' }
    elseif ($low -match '^d\*+k$' -and $low.Length -eq 4) { $restored = 'dick' }
    elseif ($low -match '^d\*+ks$' -and $low.Length -eq 5){ $restored = 'dicks' }
    elseif ($low -match '^c\*+k$' -and $low.Length -eq 4) { $restored = 'cock' }
    elseif ($low -match '^c\*+ks$' -and $low.Length -eq 5){ $restored = 'cocks' }
    elseif ($low -match '^p\*+sy$')           { $restored = 'pussy' }
    elseif ($low -match '^p\*+s$' -and $low.Length -eq 4) { $restored = 'piss' }
    elseif ($low -match '^t\*+ts$' -and $low.Length -eq 4){ $restored = 'tits' }
    elseif ($low -match '^w\*+re$')           { $restored = 'whore' }
    elseif ($low -match '^s\*+ut$')           { $restored = 'slut' }
    elseif ($low -match '^n\*+a$' -and $low.Length -eq 5) { $restored = 'nigga' }
    elseif ($low -match '^n\*+as$' -and $low.Length -eq 6){ $restored = 'niggas' }
    elseif ($low -match '^\*+$') {
        # 2) Pure-asterisk masks (e.g. NetEase **** / *******) when LRCLIB doesn't have that line
        if ($low.Length -eq 7) {
            if ($pLow -in @('it''s','its','would','so','that','the','a','this','be','are','is','was','were','just','too','still','really','got','you','i''m','im','we')) {
                $restored = 'fucking'
            }
        } elseif ($low.Length -eq 4) {
            if ($pLow -in @('the','as','what','who','why','how','where','don''t','dont','give','a','to','no','so','just','go','then','and')) {
                $restored = 'fuck'
            } elseif ($pLow -in @('my','this','that','some','bull','talk','talking','talkin','real','holy','deep','same','old')) {
                $restored = 'shit'
            } elseif ($nLow -in @('up','off','out','with','around','you','me','em','them','it','that','this','all','him','her','us')) {
                $restored = 'fuck'
            }
        } elseif ($low.Length -eq 5) {
            if ($pLow -in @('a','little','bad','dumb','stupid','you','that','my','ya','your','crazy')) {
                $restored = 'bitch'
            }
        } elseif ($low.Length -eq 3) {
            if ($pLow -in @('my','your','his','her','their','that','this','bad','dumb','broke','lazy','smart','kick','kiss','eat')) {
                $restored = 'ass'
            }
        }
    }

    if (-not $restored) { return $Token }
    if ($isCap) { $restored = $restored.Substring(0, 1).ToUpperInvariant() + $restored.Substring(1) }
    return "$lead$restored$trail"
}

function Uncensor-LyricsWithReference($TargetLines, $RefLines) {
    $refArr = @($RefLines)
    $changed = $false
    foreach ($ln in @($TargetLines)) {
        if (-not $ln -or -not $ln.Text -or ($ln.Text -notmatch '\*')) { continue }
        $yWords = @($ln.Text -split '\s+' | Where-Object { $_ -ne '' })
        if ($yWords.Count -eq 0) { continue }

        # Find best uncensored reference line (by timestamp proximity + shared words + same-length bonus)
        $bestRefWords = $null
        $bestScore = -1.0
        $yCleanSet = @{}
        foreach ($yw in $yWords) {
            if ($yw -notmatch '\*') {
                $c = ($yw -replace '[^a-zA-Z0-9'']', '').ToLowerInvariant()
                if ($c.Length -ge 1) { $yCleanSet[$c] = $true }
            }
        }
        foreach ($rl in $refArr) {
            if (-not $rl -or -not $rl.Text -or ($rl.Text -match '\*')) { continue }
            $rWords = @($rl.Text -split '\s+' | Where-Object { $_ -ne '' })
            if ($rWords.Count -eq 0) { continue }
            $timeScore = 0.0
            if ($rl.PSObject.Properties['TimeSec'] -and $ln.PSObject.Properties['TimeSec']) {
                $dt = [Math]::Abs([double]$rl.TimeSec - [double]$ln.TimeSec)
                if ($dt -le 5.0) { $timeScore = 5.0 - $dt }
            }
            $overlap = 0
            foreach ($rw in $rWords) {
                $rc = ($rw -replace '[^a-zA-Z0-9'']', '').ToLowerInvariant()
                if ($rc.Length -ge 1 -and $yCleanSet.ContainsKey($rc)) { $overlap++ }
            }
            $lenBonus = if ($rWords.Count -eq $yWords.Count) { 2.5 } else { 0.0 }
            $score = ($overlap * 2.0) + $timeScore + $lenBonus
            if (($overlap -ge 2 -or ($overlap -ge 1 -and ($rWords.Count -eq $yWords.Count -or $timeScore -gt 1.0))) -and $score -gt $bestScore) {
                $bestScore = $score
                $bestRefWords = $rWords
            }
        }

        $lineChanged = $false
        for ($i = 0; $i -lt $yWords.Count; $i++) {
            $tok = $yWords[$i]
            if ($tok -notmatch '\*') { continue }
            $prevW = if ($i -gt 0) { $yWords[$i - 1] } else { '' }
            $nextW = if (($i + 1) -lt $yWords.Count) { $yWords[$i + 1] } else { '' }
            $replacement = $null

            # Try wildcard pattern, exact slot, or neighbor match from uncensored reference line
            if ($null -ne $bestRefWords) {
                $pClean = ($prevW -replace '[^a-zA-Z0-9'']', '').ToLowerInvariant()
                $nClean = ($nextW -replace '[^a-zA-Z0-9'']', '').ToLowerInvariant()
                $lead = ''; $core = $tok; $trail = ''
                if ($tok -match '^([^a-zA-Z\*]*)([a-zA-Z\*]+)([^a-zA-Z\*]*)$') { $lead = $Matches[1]; $core = $Matches[2]; $trail = $Matches[3] }

                # Build wildcard regex from masked core (e.g. w**ker -> ^w..ker$, ****ing -> ^....ing$)
                $wildRx = '^' + (([regex]::Escape($core)) -replace '\\\*', '.') + '$'

                $candWord = $null
                # 1) Same word count + wildcard match at exact position $i (100% precision!)
                if ($bestRefWords.Count -eq $yWords.Count) {
                    $cAtI = $bestRefWords[$i] -replace '^[^a-zA-Z0-9'']+|[^a-zA-Z0-9'']+$', ''
                    if ($cAtI -match $wildRx) { $candWord = $bestRefWords[$i] }
                }
                # 2) Wildcard regex match near index $i (handles slight word-split differences!)
                if (-not $candWord) {
                    for ($j = [Math]::Max(0, $i - 3); $j -le [Math]::Min($bestRefWords.Count - 1, $i + 3); $j++) {
                        $cj = $bestRefWords[$j] -replace '^[^a-zA-Z0-9'']+|[^a-zA-Z0-9'']+$', ''
                        if ($cj -match $wildRx) { $candWord = $bestRefWords[$j]; break }
                    }
                }
                # 3) Exact neighbor bracket match (prev + next)
                if (-not $candWord) {
                    for ($j = 0; $j -lt $bestRefWords.Count; $j++) {
                        $rp = if ($j -gt 0) { ($bestRefWords[$j - 1] -replace '[^a-zA-Z0-9'']', '').ToLowerInvariant() } else { '' }
                        $rn = if (($j + 1) -lt $bestRefWords.Count) { ($bestRefWords[$j + 1] -replace '[^a-zA-Z0-9'']', '').ToLowerInvariant() } else { '' }
                        if (($pClean -ne '' -and $rp -eq $pClean) -and ($nClean -ne '' -and $rn -eq $nClean)) {
                            $candWord = $bestRefWords[$j]; break
                        }
                    }
                }
                # 4) Same word count -> exact positional match
                if (-not $candWord -and $bestRefWords.Count -eq $yWords.Count) {
                    $candWord = $bestRefWords[$i]
                }
                # 5) Single neighbor + close index match
                if (-not $candWord) {
                    for ($j = [Math]::Max(0, $i - 2); $j -le [Math]::Min($bestRefWords.Count - 1, $i + 2); $j++) {
                        $rp = if ($j -gt 0) { ($bestRefWords[$j - 1] -replace '[^a-zA-Z0-9'']', '').ToLowerInvariant() } else { '' }
                        $rn = if (($j + 1) -lt $bestRefWords.Count) { ($bestRefWords[$j + 1] -replace '[^a-zA-Z0-9'']', '').ToLowerInvariant() } else { '' }
                        if (($pClean -ne '' -and $rp -eq $pClean) -or ($nClean -ne '' -and $rn -eq $nClean)) {
                            $candWord = $bestRefWords[$j]; break
                        }
                    }
                }

                if ($candWord -and ($candWord -notmatch '\*')) {
                    $cleanCand = $candWord -replace '^[^a-zA-Z0-9'']+|[^a-zA-Z0-9'']+$', ''
                    if ($cleanCand) { $replacement = "$lead$cleanCand$trail" }
                }
            }

            # Fallback pattern unmasker if LRCLIB didn't have this line
            if (-not $replacement) {
                $fallback = Unmask-CensoredWord $tok $prevW $nextW
                if ($fallback -ne $tok) { $replacement = $fallback }
            }

            if ($replacement -and $replacement -ne $tok) {
                $yWords[$i] = $replacement
                $lineChanged = $true
            }
        }

        if ($lineChanged) {
            $ln.Text = ($yWords -join ' ')
            $changed = $true
        }
    }
    return $changed
}

function Poll-PendingLyrics {
    if ($null -eq $script:PendingLyricsTask -or -not $script:PendingLyricsTask.IsCompleted) { return }
    $task = $script:PendingLyricsTask; $key = $script:PendingLyricsKey; $stage = $script:PendingLyricsStage; $query = $script:PendingLyricsQuery
    $script:PendingLyricsTask = $null

    if ($key -ne $script:CurrentLyricsTrack) { return }

    # Background uncensor pass for NetEase YRC lyrics (merges uncensored words from LRCLIB while keeping 1:1 YRC WordTimes!)
    if ($stage -eq 'yrc_uncensor' -or $stage -eq 'yrc_uncensor_search') {
        $refLines = @()
        if (-not $task.IsFaulted -and -not $task.IsCanceled) {
            try {
                $json = $task.Result | ConvertFrom-Json
                if ($stage -eq 'yrc_uncensor') {
                    $synced = Get-JsonProp $json 'syncedLyrics'
                    $plain  = Get-JsonProp $json 'plainLyrics'
                    if ($synced) { $refLines = @(Parse-LrcLyrics $synced) }
                    elseif ($plain) {
                        $refLines = @($plain -split "`r?`n" | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | ForEach-Object { [pscustomobject]@{ Text = $_.Trim() } })
                    }
                } else {
                    foreach ($item in @($json)) {
                        $synced = Get-JsonProp $item 'syncedLyrics'
                        $plain  = Get-JsonProp $item 'plainLyrics'
                        if ($synced -and ($synced -notmatch '\*')) { $refLines = @(Parse-LrcLyrics $synced); break }
                        if ($plain  -and ($plain  -notmatch '\*')) {
                            $refLines = @($plain -split "`r?`n" | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | ForEach-Object { [pscustomobject]@{ Text = $_.Trim() } }); break
                        }
                    }
                }
            } catch {}
        }
        if ($refLines.Count -eq 0 -and $stage -eq 'yrc_uncensor') {
            $searchUrl = "https://lrclib.net/api/search?q=$([Uri]::EscapeDataString($query))"
            $script:PendingLyricsKey = $key; $script:PendingLyricsStage = 'yrc_uncensor_search'; $script:PendingLyricsQuery = $query
            try { $script:PendingLyricsTask = $script:HttpClient.GetStringAsync($searchUrl); return } catch { $script:PendingLyricsTask = $null }
        }
        $existing = if ($script:LyricsCache.ContainsKey($key)) { $script:LyricsCache[$key] } else { $script:CurrentLyrics }
        if ($existing -and @($existing).Count -gt 0) {
            $didChange = Uncensor-LyricsWithReference $existing $refLines
            # Ironclad guarantee: if any '*' censor still remains and LRCLIB has clean timed syncedLyrics, use LRCLIB!
            if ((Test-HasCensoredLyrics $existing) -and $refLines.Count -gt 0 -and $refLines[0].PSObject.Properties['TimeSec'] -and -not (Test-HasCensoredLyrics $refLines)) {
                $script:LyricsCache[$key] = $refLines
                if ($key -eq $script:CurrentLyricsTrack) { $script:CurrentLyrics = $refLines }
                $existing = $refLines
                $didChange = $true
            }
            Analyze-SongContext $existing $songTitle.Text $artistName.Text
            if ($didChange -and $key -eq $script:CurrentLyricsTrack) {
                $script:LastLyricIndex = -99
                Render-ProgressFromTimeline
            }
        }
        return
    }

    $parsed = @()
    if (-not $task.IsFaulted -and -not $task.IsCanceled) {
        try {
            if ($stage -eq 'yrc_search') {
                $respMsg = $task.Result
                if ($respMsg.IsSuccessStatusCode) {
                    $json = ($respMsg.Content.ReadAsStringAsync().Result) | ConvertFrom-Json
                    $resObj = Get-JsonProp $json 'result'
                    $songs  = Get-JsonProp $resObj 'songs'
                    $targetDur = $script:TrackDuration.TotalSeconds
                    $bestId = 0L; $bestDiff = 999.0
                    foreach ($s in @($songs)) {
                        $dt = Get-JsonProp $s 'dt'
                        $sid = Get-JsonProp $s 'id'
                        if ($null -eq $dt -or $null -eq $sid) { continue }
                        $durS = ([double]$dt) / 1000.0
                        $diff = if ($targetDur -gt 5) { [Math]::Abs($durS - $targetDur) } else { 1.0 }
                        if ($diff -le 4.0 -and $diff -lt $bestDiff) {
                            $bestDiff = $diff
                            $bestId = [long]$sid
                        }
                    }
                    if ($bestId -gt 0) {
                        $script:PendingLyricsKey = $key; $script:PendingLyricsStage = 'yrc_fetch'; $script:PendingLyricsQuery = $query
                        $script:PendingLyricsTask = Start-AsyncYrcFetch $bestId
                        if ($null -ne $script:PendingLyricsTask) { return }
                    }
                }
            } elseif ($stage -eq 'yrc_fetch') {
                $respMsg = $task.Result
                if ($respMsg.IsSuccessStatusCode) {
                    $json = ($respMsg.Content.ReadAsStringAsync().Result) | ConvertFrom-Json
                    $yrcObj = Get-JsonProp $json 'yrc'
                    $yrcStr = Get-JsonProp $yrcObj 'lyric'
                    if (-not [string]::IsNullOrWhiteSpace($yrcStr)) {
                        $yrcCand = @(Parse-YrcLyrics $yrcStr)
                        if (Test-HasCensoredLyrics $yrcCand) {
                            # NetEase censored this track! First check NetEase's own LRC if uncensored; otherwise skip straight to LRCLIB original lyrics!
                            $lrcObj = Get-JsonProp $json 'lrc'
                            $lrcStr = Get-JsonProp $lrcObj 'lyric'
                            if (-not [string]::IsNullOrWhiteSpace($lrcStr) -and ($lrcStr -notmatch '\*')) {
                                [void](Uncensor-LyricsWithReference $yrcCand (Parse-LrcLyrics $lrcStr))
                            }
                            if (Test-HasCensoredLyrics $yrcCand) {
                                # Save unmasked copy only as last-resort backup if LRCLIB has nothing, and immediately fetch original uncensored LRCLIB!
                                [void](Uncensor-LyricsWithReference $yrcCand @())
                                $script:FallbackUncensoredYrc = $yrcCand
                                $parsed = @()
                            } else {
                                $parsed = $yrcCand
                            }
                        } else {
                            $parsed = $yrcCand
                        }
                    }
                }
            } elseif ($stage -eq 'get') {
                $json = $task.Result | ConvertFrom-Json
                $synced = Get-JsonProp $json 'syncedLyrics'
                $gotDur = Get-JsonProp $json 'duration'
                $targetDur = $script:TrackDuration.TotalSeconds
                $durOk = ($targetDur -le 5 -or $null -eq $gotDur -or [Math]::Abs([double]$gotDur - $targetDur) -le 4.5)
                if ($synced -and $durOk -and ($synced -notmatch '\*')) {
                    $parsed = @(Parse-LrcLyrics $synced)
                }
            } elseif ($stage -eq 'search') {
                $json = $task.Result | ConvertFrom-Json
                if ($null -ne $json) {
                    $targetDur = $script:TrackDuration.TotalSeconds
                    $bestScore = 999999.0
                    $bestParsed = @()
                    foreach ($item in @($json)) {
                        $synced = Get-JsonProp $item 'syncedLyrics'
                        if (-not $synced) { continue }
                        $cand = @(Parse-LrcLyrics $synced)
                        if ($cand.Count -eq 0) { continue }
                        $candDur = Get-JsonProp $item 'duration'
                        $durDiff = if ($targetDur -gt 5 -and $null -ne $candDur) { [Math]::Abs([double]$candDur - $targetDur) } else { 5.0 }
                        $hasWordTs = ($synced -match '<\d{1,2}:\d{2}(?:\.\d{1,3})?>')
                        $wordBonus = if ($hasWordTs) { 2.5 } else { 0.0 }
                        $censorPenalty = if ($synced -match '\*') { 50.0 } else { 0.0 }
                        $score = $durDiff - $wordBonus + $censorPenalty
                        if ($score -lt $bestScore) {
                            $bestScore = $score
                            $bestParsed = $cand
                        }
                    }
                    $parsed = $bestParsed
                    if (Test-HasCensoredLyrics $parsed) { [void](Uncensor-LyricsWithReference $parsed @()) }
                }
            }
        } catch {}
    }

    # Seamless fallback chain: yrc_search/yrc_fetch -> LRCLIB /api/get -> LRCLIB /api/search -> unmasked YRC backup
    if ($parsed.Count -eq 0 -and ($stage -eq 'yrc_search' -or $stage -eq 'yrc_fetch')) {
        $script:PendingLyricsKey = $key; $script:PendingLyricsStage = 'get'; $script:PendingLyricsQuery = $query
        try { $script:PendingLyricsTask = $script:HttpClient.GetStringAsync($script:PendingLrcGetUrl); return } catch { $script:PendingLyricsTask = $null }
    }
    if ($parsed.Count -eq 0 -and $stage -eq 'get') {
        $searchUrl = "https://lrclib.net/api/search?q=$([Uri]::EscapeDataString($query))"
        $script:PendingLyricsKey = $key; $script:PendingLyricsStage = 'search'; $script:PendingLyricsQuery = $query
        try { $script:PendingLyricsTask = $script:HttpClient.GetStringAsync($searchUrl); return } catch { $script:PendingLyricsTask = $null }
    }
    if ($parsed.Count -eq 0 -and $script:FallbackUncensoredYrc.Count -gt 0) {
        $parsed = $script:FallbackUncensoredYrc
    }

    $script:LyricsCache[$key] = $parsed
    if ($key -eq $script:CurrentLyricsTrack) {
        $script:CurrentLyrics = $parsed
        $script:LastLyricIndex = -99
        $script:LyricsStatus = if ($parsed.Count -gt 0) { 'ready' } else { 'none' }
        Analyze-SongContext $parsed $songTitle.Text $artistName.Text
        if ($script:LyricsStatus -eq 'none') {
            $lyricLine1.Text = [char]0x266A + '  No lyrics available for this track'
            $lyricLine2.Text = ''
        }
        Update-LyricsVisibility
        Render-ProgressFromTimeline
    }
}

function Build-WordFxPanels([string]$LineText, $WordTimes = $null) {
    $lyricWordPanel.Children.Clear()
    $subWordPanel.Children.Clear()
    $script:CurrentWordItems = @()
    $script:LastActiveWordIdx = -1

    if ([string]::IsNullOrWhiteSpace($LineText)) { return }
    $words = @($LineText -split '\s+' | Where-Object { $_ -ne '' })
    if ($words.Count -eq 0) { return }

    $totalWeight = 0.0
    $weights = New-Object 'double[]' $words.Count
    for ($i = 0; $i -lt $words.Count; $i++) {
        $w = $words[$i]
        $punctBonus = if ($w -match '[,;:\.\!\?]$') { 2.4 } else { 0.8 }
        $wt = [Math]::Max(1.6, ($w.Length * 0.95) + $punctBonus)
        $weights[$i] = $wt
        $totalWeight += $wt
    }
    $baseHex = if ($script:Settings.TextColor -eq 'Auto') { $script:ActiveAccentHex } else { $script:Settings.TextColor }
    $baseBrush = New-HexBrush $baseHex 255
    $cardFontSize = $lyricLine1.FontSize
    $usePowerFx = ($script:Settings.LyricVisualMode -eq 'WordFX')

    # Pre-scan 3-word and 2-word phrases + line-level context disambiguation (e.g. "mine" in Minecraft vs "be mine"!)
    $phraseOverrides = New-Object 'string[]' $words.Count
    if ($usePowerFx -and $words.Count -ge 1) {
        $cleaned = New-Object 'string[]' $words.Count
        for ($i = 0; $i -lt $words.Count; $i++) { $cleaned[$i] = ($words[$i] -replace '[^a-zA-Z]', '').ToLowerInvariant() }
        $fullCleanLine = ($cleaned -join ' ')
        $isMiningContext = ($fullCleanLine -match '\b(minecraft|diamond|diamonds|pickaxe|ore|dig|digging|cave|caves|block|blocks|stone|iron|coal|creeper|emerald|redstone|nether|obsidian|craft|crafting|torch)\b')
        for ($i = 0; $i -lt $words.Count; $i++) {
            if ($cleaned[$i] -eq 'mine' -and $isMiningContext) {
                $phraseOverrides[$i] = 'Money'
                continue
            }
            if (($i + 2) -lt $words.Count) {
                $p3 = "$($cleaned[$i]) $($cleaned[$i+1]) $($cleaned[$i+2])"
                if ($script:PowerPhraseMap.ContainsKey($p3)) {
                    $fx = $script:PowerPhraseMap[$p3]
                    $phraseOverrides[$i] = $fx; $phraseOverrides[$i+1] = $fx; $phraseOverrides[$i+2] = $fx
                    continue
                }
            }
            if (($i + 1) -lt $words.Count -and -not $phraseOverrides[$i]) {
                $p2 = "$($cleaned[$i]) $($cleaned[$i+1])"
                if ($script:PowerPhraseMap.ContainsKey($p2)) {
                    $fx = $script:PowerPhraseMap[$p2]
                    $phraseOverrides[$i] = $fx; $phraseOverrides[$i+1] = $fx
                }
            }
        }
    }

    $list = New-Object System.Collections.Generic.List[object]
    $cum = 0.0
    for ($i = 0; $i -lt $words.Count; $i++) {
        $w = $words[$i]
        $startNorm = if ($totalWeight -gt 0) { $cum / $totalWeight } else { 0.0 }
        $cum += $weights[$i]
        $fxType = if ($usePowerFx) {
            $rawFx = if ($phraseOverrides[$i]) { $phraseOverrides[$i] } else { Get-PowerWordEffect $w }
            $cleanW = if ($cleaned -and $i -lt $cleaned.Length) { $cleaned[$i] } else { ($w -replace '[^a-zA-Z]', '').ToLowerInvariant() }
            Resolve-ContextualWordFx $rawFx $cleanW $fullCleanLine
        } else { $null }
        $fgBrush = if ($fxType) { $script:PowerWordBrushes[$fxType] } else { $baseBrush }
        $weight  = if ($fxType) { [System.Windows.FontWeights]::ExtraBold } else { [System.Windows.FontWeights]::Bold }

        # Card word TextBlock
        $ctb = New-Object System.Windows.Controls.TextBlock
        $ctb.Text = $w
        $ctb.FontFamily = $window.FontFamily
        $ctb.FontSize = $cardFontSize
        $ctb.FontWeight = $weight
        $ctb.Foreground = $fgBrush
        $ctb.Opacity = 0.36
        $ctb.Margin = [System.Windows.Thickness]::new(0, 0, 5, 0)
        $ctb.RenderTransformOrigin = [System.Windows.Point]::new(0.5, 0.75)
        $cScale = New-Object System.Windows.Media.ScaleTransform(1.0, 1.0)
        $cTrans = New-Object System.Windows.Media.TranslateTransform(0.0, 0.0)
        $cGrp = New-Object System.Windows.Media.TransformGroup
        $cGrp.Children.Add($cScale); $cGrp.Children.Add($cTrans)
        $ctb.RenderTransform = $cGrp
        $null = $lyricWordPanel.Children.Add($ctb)

        # Subtitle window word TextBlock (respects Subtitle Bar Size preset!)
        $stb = New-Object System.Windows.Controls.TextBlock
        $stb.Text = $w
        $stb.FontFamily = $subtitleWindow.FontFamily
        $stb.FontSize = $subLine1.FontSize
        $stb.FontWeight = $weight
        $stb.Foreground = $fgBrush
        $stb.Opacity = 0.36
        $subGap = [Math]::Max(6, [int][Math]::Round($subLine1.FontSize * 0.36))
        $stb.Margin = [System.Windows.Thickness]::new(0, 0, $subGap, 0)
        $stb.RenderTransformOrigin = [System.Windows.Point]::new(0.5, 0.75)
        $sScale = New-Object System.Windows.Media.ScaleTransform(1.0, 1.0)
        $sTrans = New-Object System.Windows.Media.TranslateTransform(0.0, 0.0)
        $sGrp = New-Object System.Windows.Media.TransformGroup
        $sGrp.Children.Add($sScale); $sGrp.Children.Add($sTrans)
        $stb.RenderTransform = $sGrp
        $null = $subWordPanel.Children.Add($stb)

        $wSec = if ($null -ne $WordTimes -and $i -lt $WordTimes.Count) { [double]$WordTimes[$i] } else { -1.0 }
        $list.Add([pscustomobject]@{
            StartNorm = $startNorm
            WordSec   = $wSec
            FxType    = $fxType
            CardTb    = $ctb; CardScale = $cScale; CardTrans = $cTrans
            SubTb     = $stb; SubScale  = $sScale; SubTrans  = $sTrans
        })
    }
    $script:CurrentWordItems = $list.ToArray()
}

function Animate-WordPop($Tb, $Sc, $Tr, [string]$FxType, [bool]$IsBigSub) {
    # Zero-animation crisp highlight only when throttling in-game
    if (Test-ShouldThrottleInGame) {
        $Tb.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null)
        $Tb.Opacity = 1.0
        $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, $null)
        $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, $null)
        $scVal = if ($FxType) { 1.10 } else { 1.04 }
        $Sc.ScaleX = $scVal; $Sc.ScaleY = $scVal
        return
    }
    $cubicOut = New-Object System.Windows.Media.Animation.CubicEase
    $cubicOut.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseOut
    $backOut = New-Object System.Windows.Media.Animation.BackEase
    $backOut.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseOut
    $backOut.Amplitude = 0.55

    $mood = Get-ActiveSongMoodProfile
    $wMult = (Get-FxIntensityConfig).WordMult * (0.85 + ($mood.IntMult * 0.15))
    $baseLift = if ($IsBigSub) { -5.0 } else { -3.0 }
    $lift = $baseLift * $wMult
    $opDur = [int][Math]::Round(130 * $mood.SpeedMult)
    $Tb.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim $Tb.Opacity 1.0 $opDur $cubicOut))

    switch ($FxType) {
        'Fire' {
            # Fiery surge up & flicker scale
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 1.0 1.22 180 $backOut))
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 1.0 1.26 180 $backOut))
            $Tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 0.0 ($lift * 1.45) 180 $cubicOut))
        }
        'Electric' {
            # Snappy electric horizontal jolt + sharp pop
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 1.28 1.16 140 $cubicOut))
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 1.28 1.16 140 $cubicOut))
            $jolt = New-EaseAnim -4.0 0.0 160 $backOut
            $Tr.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, $jolt)
            $Tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 0.0 $lift 120 $cubicOut))
        }
        'Love' {
            # Warm heartbeat swell
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 0.96 1.22 240 $backOut))
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 0.96 1.22 240 $backOut))
            $Tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 0.0 ($lift * 1.1) 220 $cubicOut))
        }
        'Star' {
            # Radiant skyward float-up
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 1.0 1.20 240 $cubicOut))
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 1.0 1.20 240 $cubicOut))
            $Tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 2.0 ($lift * 1.75) 260 $cubicOut))
        }
        'Ice' {
            # Cool smooth downward drift
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 1.0 1.14 240 $cubicOut))
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 1.0 1.14 240 $cubicOut))
            $Tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim -4.0 1.5 260 $cubicOut))
        }
        'Dark' {
            # Heavy dramatic drop-in punch
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 1.30 1.15 190 $cubicOut))
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 1.30 1.15 190 $cubicOut))
            $Tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim -5.0 1.0 190 $cubicOut))
        }
        'Hype' {
            # High-energy spring hop
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 0.92 1.24 190 $backOut))
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 0.92 1.24 190 $backOut))
            $Tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 3.0 ($lift * 1.65) 190 $backOut))
        }
        'Money' {
            # Crisp luxe bling pop
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 0.94 1.25 180 $backOut))
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 0.94 1.25 180 $backOut))
            $Tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 0.0 ($lift * 1.35) 180 $cubicOut))
        }
        'Cosmic' {
            # Weightless orbital float-up
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 0.95 1.18 260 $cubicOut))
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 0.95 1.18 260 $cubicOut))
            $Tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 3.0 ($lift * 1.8) 280 $cubicOut))
        }
        'Time' {
            # Crisp rhythmic clock-tick nudge
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 1.18 1.10 140 $cubicOut))
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 1.18 1.10 140 $cubicOut))
            $Tr.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, (New-EaseAnim 3.5 0.0 150 $cubicOut))
        }
        'Wind' {
            # Smooth sideways wind-glide swoosh
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 1.0 1.14 220 $cubicOut))
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 1.0 1.12 220 $cubicOut))
            $Tr.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, (New-EaseAnim -8.0 0.0 240 $cubicOut))
            $Tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 0.0 $lift 220 $cubicOut))
        }
        'Toxic' {
            # Glitchy cyber horizontal snap
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 1.30 1.16 130 $cubicOut))
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 0.88 1.18 130 $cubicOut))
            $Tr.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, (New-EaseAnim 5.5 0.0 140 $backOut))
        }
        'Nature' {
            # Gentle blooming swell
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 0.90 1.20 250 $backOut))
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 0.90 1.20 250 $backOut))
            $Tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 2.0 ($lift * 1.2) 240 $cubicOut))
        }
        'Royal' {
            # Regal elevated crown rise
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 0.96 1.26 220 $backOut))
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 0.96 1.26 220 $backOut))
            $Tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 0.0 ($lift * 1.65) 220 $cubicOut))
        }
        'Sound' {
            # Rhythmic harmonic wave bounce
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 0.94 1.20 180 $backOut))
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 0.94 1.22 180 $backOut))
            $Tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 2.0 ($lift * 1.3) 180 $backOut))
        }
        'Desire' {
            # Warm magnetic pull-in swell
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 0.95 1.22 210 $backOut))
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 0.95 1.22 210 $backOut))
            $Tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 0.0 ($lift * 1.2) 210 $cubicOut))
        }
        'Urgent' {
            # Sharp emphatic stamp pop
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 1.28 1.15 140 $cubicOut))
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 1.28 1.15 140 $cubicOut))
            $Tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim ($lift * 1.4) 0.0 150 $cubicOut))
        }
        'Heartache' {
            # Gentle melancholic sigh drop
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 1.0 1.12 240 $cubicOut))
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 1.0 1.12 240 $cubicOut))
            $Tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim -3.0 2.0 260 $cubicOut))
        }
        'Smoke' {
            # Dreamy hazy swell & float upward
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 0.96 1.18 280 $cubicOut))
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 0.96 1.18 280 $cubicOut))
            $Tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 2.0 ($lift * 1.4) 300 $cubicOut))
        }
        'Blade' {
            # Razor-sharp diagonal slice snap
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 1.32 1.14 130 $cubicOut))
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 1.24 1.12 130 $cubicOut))
            $Tr.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, (New-EaseAnim -8.0 2.0 130 $cubicOut))
            $Tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 3.0 ($lift * 1.1) 130 $cubicOut))
        }
        'Explicit' {
            # Heavy rebellious punch + snappy jolt
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 1.34 1.18 150 $backOut))
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 1.34 1.18 150 $backOut))
            $Tr.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, (New-EaseAnim -5.0 0.0 150 $backOut))
            $Tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 0.0 ($lift * 1.4) 140 $cubicOut))
        }
        'Ocean' {
            # Smooth wavey liquid sway left -> right + buoyant bob
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 1.0 1.18 220 $cubicOut))
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 1.0 1.18 220 $cubicOut))
            $Tr.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, (New-EaseAnim -7.0 4.0 260 $cubicOut))
            $Tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 3.0 ($lift * 1.15) 240 $cubicOut))
        }
        'Joy' {
            # Cheerful bouncy lift
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 0.92 1.22 190 $backOut))
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 0.92 1.22 190 $backOut))
            $Tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 2.0 ($lift * 1.45) 190 $backOut))
        }
        default {
            # Clean smooth spotlight pop
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim 1.0 1.11 160 $cubicOut))
            $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim 1.0 1.11 160 $cubicOut))
            $Tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 0.0 ($lift * 0.75) 160 $cubicOut))
        }
    }
}

function Settle-Word($Tb, $Sc, $Tr) {
    if (Test-ShouldThrottleInGame) {
        $Tb.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null); $Tb.Opacity = 0.92
        $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, $null); $Sc.ScaleX = 1.0
        $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, $null); $Sc.ScaleY = 1.0
        $Tr.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, $null); $Tr.X = 0.0
        $Tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, $null); $Tr.Y = 0.0
        return
    }
    $cubicOut = New-Object System.Windows.Media.Animation.CubicEase
    $cubicOut.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseOut
    $Tb.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim $Tb.Opacity 0.92 200 $cubicOut))
    $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-EaseAnim $Sc.ScaleX 1.0 220 $cubicOut))
    $Sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-EaseAnim $Sc.ScaleY 1.0 220 $cubicOut))
    $Tr.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, (New-EaseAnim $Tr.X 0.0 200 $cubicOut))
    $Tr.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim $Tr.Y 0.0 220 $cubicOut))
}

function Highlight-ActiveLyricWord([int]$ActiveIdx) {
    $count = $script:CurrentWordItems.Count
    if ($count -eq 0) { return }
    $showCard = ($lyricsSection.Visibility -eq [System.Windows.Visibility]::Visible)
    $showSub  = $subtitleWindow.IsVisible

    for ($i = 0; $i -lt $count; $i++) {
        $w = $script:CurrentWordItems[$i]
        if ($i -eq $ActiveIdx) {
            if ($showCard) { Animate-WordPop $w.CardTb $w.CardScale $w.CardTrans $w.FxType $false }
            if ($showSub)  { Animate-WordPop $w.SubTb  $w.SubScale  $w.SubTrans  $w.FxType $true }
            # Briefly tint the accent bar + fire fullscreen edge FX on Power-Words!
            if ($w.FxType -and $script:Settings.LyricVisualMode -eq 'WordFX') {
                $fxBrush = New-HexBrush $script:PowerWordHex[$w.FxType] 255
                $lyricAccentBar.Background  = $fxBrush
                $subLyricGlowBar.Background = $fxBrush
                if ($script:Settings.ScreenWordFx) { Trigger-ScreenWordFx $w.FxType }
            } else {
                $accBrush = New-HexBrush $script:ActiveAccentHex 255
                $lyricAccentBar.Background  = $accBrush
                $subLyricGlowBar.Background = $accBrush
            }
        } elseif ($i -lt $ActiveIdx) {
            if ($showCard) { Settle-Word $w.CardTb $w.CardScale $w.CardTrans }
            if ($showSub)  { Settle-Word $w.SubTb  $w.SubScale  $w.SubTrans }
        }
    }
}

function Apply-LyricVisualMode([string]$ModeName) {
    $script:Settings.LyricVisualMode = $ModeName
    Save-Settings
    $useWords = ($ModeName -ne 'Classic')
    $subLyricBarTrack.Visibility = if ($useWords) { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
    if ($script:CurrentLyricIsReal -and $useWords -and -not [string]::IsNullOrWhiteSpace($lyricLine1.Text)) {
        Build-WordFxPanels $lyricLine1.Text
        $lyricWordPanel.Visibility = [System.Windows.Visibility]::Visible
        $lyricLine1.Visibility     = [System.Windows.Visibility]::Collapsed
        $subWordPanel.Visibility   = [System.Windows.Visibility]::Visible
        $subLine1.Visibility       = [System.Windows.Visibility]::Collapsed
    } else {
        $lyricWordPanel.Visibility = [System.Windows.Visibility]::Collapsed
        $lyricLine1.Visibility     = [System.Windows.Visibility]::Visible
        $subWordPanel.Visibility   = [System.Windows.Visibility]::Collapsed
        $subLine1.Visibility       = [System.Windows.Visibility]::Visible
    }
    Update-PillHighlights
}

function Apply-FxIntensity([string]$Level) {
    $script:Settings.FxIntensity = $Level
    Save-Settings
    Update-PillHighlights
    if ($script:Settings.ScreenWordFx) { Trigger-ScreenWordFx 'Star' -Force }
}

$fxIntLowBtn.Add_Click({ Apply-FxIntensity 'Low' })
$fxIntMedBtn.Add_Click({ Apply-FxIntensity 'Medium' })
$fxIntHighBtn.Add_Click({ Apply-FxIntensity 'High' })
$fxIntMaxBtn.Add_Click({ Apply-FxIntensity 'Max' })

$screenFxRow.Add_MouseLeftButtonDown({
    param($s, $e)
    $e.Handled = $true
    $script:Settings.ScreenWordFx = -not $script:Settings.ScreenWordFx
    Save-Settings
    Update-PillHighlights
    if ($script:Settings.ScreenWordFx) { Trigger-ScreenWordFx 'Star' -Force }
})
$drumFxRow.Add_MouseLeftButtonDown({
    param($s, $e)
    $e.Handled = $true
    $script:Settings.DrumHitFx = -not $script:Settings.DrumHitFx
    Save-Settings
    Update-PillHighlights
    if ($script:Settings.DrumHitFx) { Trigger-DrumHitFx 0.9 -Force }
})
$contextMoodRow.Add_MouseLeftButtonDown({
    param($s, $e)
    $e.Handled = $true
    $script:Settings.ContextMoodFx = -not $script:Settings.ContextMoodFx
    Save-Settings
    if ($script:Settings.ContextMoodFx -and $script:CurrentLyrics.Count -gt 0) {
        Analyze-SongContext $script:CurrentLyrics $songTitle.Text $artistName.Text
    } else {
        Update-PillHighlights
    }
    $script:LastLyricIndex = -99
    Render-ProgressFromTimeline
})

$lyricWordFxBtn.Add_Click({ Apply-LyricVisualMode 'WordFX' })
$lyricSpotBtn.Add_Click({ Apply-LyricVisualMode 'Spotlight' })
$lyricClassicBtn.Add_Click({ Apply-LyricVisualMode 'Classic' })

function Render-LyricsAtSecond([double]$PosSec) {
    if (-not $script:Settings.ShowLyrics -and -not $script:Settings.SubtitleMode) { Update-LyricsVisibility; return }
    if ($script:CurrentLyrics.Count -eq 0) {
        $script:CurrentLyricIsReal = $false
        $script:CurrentWordItems = @()
        $lyricWordPanel.Visibility = [System.Windows.Visibility]::Collapsed
        $lyricLine1.Visibility     = [System.Windows.Visibility]::Visible
        $subWordPanel.Visibility   = [System.Windows.Visibility]::Collapsed
        $subLine1.Visibility       = [System.Windows.Visibility]::Visible
        if ($script:LyricsStatus -eq 'none') {
            $lyricLine1.Text = [char]0x266A + '  No lyrics available for this track'
            $lyricLine2.Text = ''
        }
        $subLine1.Text = ''; $subLine2.Text = ''
        Update-LyricsVisibility
        return
    }
    $targetSec = $PosSec
    $idx = -1
    for ($i = 0; $i -lt $script:CurrentLyrics.Count; $i++) {
        if ($script:CurrentLyrics[$i].TimeSec -le $targetSec) { $idx = $i } else { break }
    }
    if ($idx -eq $script:LastLyricIndex) {
        Update-SubtitleWindowVisibility
        return
    }
    $script:LastLyricIndex = $idx
    $useWords = ($script:Settings.LyricVisualMode -ne 'Classic')

    if ($idx -lt 0) {
        $script:CurrentLyricIsReal = $false
        $script:CurrentWordItems = @()
        $l1 = [char]0x266A + '  ...'
        $l2 = $script:CurrentLyrics[0].Text
        $lyricWordPanel.Visibility = [System.Windows.Visibility]::Collapsed
        $lyricLine1.Visibility     = [System.Windows.Visibility]::Visible
        $subWordPanel.Visibility   = [System.Windows.Visibility]::Collapsed
        $subLine1.Visibility       = [System.Windows.Visibility]::Visible
        $lyricLine1.Text = $l1; $lyricLine2.Text = $l2
        $subLine1.Text   = $l1; $subLine2.Text   = $l2
        $subLyricGlowScale.ScaleX = 0.04
    } else {
        $script:CurrentLyricIsReal   = $true
        $script:CurrentLyricStartSec = [double]$script:CurrentLyrics[$idx].TimeSec
        $script:AudioLineProg        = 0.0
        $script:LastWordTickMs       = $script:WordTickSw.ElapsedMilliseconds
        $l1 = $script:CurrentLyrics[$idx].Text
        $l2 = if (($idx + 1) -lt $script:CurrentLyrics.Count) { $script:CurrentLyrics[$idx + 1].Text } else { '' }
        # Use exact YRC EndSec when available, otherwise balanced natural pacing!
        $exactEnd = if ($script:CurrentLyrics[$idx].PSObject.Properties['EndSec'] -and $script:CurrentLyrics[$idx].EndSec -gt $script:CurrentLyricStartSec) { [double]$script:CurrentLyrics[$idx].EndSec } else { -1.0 }
        if ($exactEnd -gt 0) {
            $script:CurrentLyricEndSec = $exactEnd
        } else {
            $rawGap = if (($idx + 1) -lt $script:CurrentLyrics.Count) { [double]$script:CurrentLyrics[$idx + 1].TimeSec - $script:CurrentLyricStartSec } else { 3.5 }
            $naturalDur = [Math]::Max(2.2, ($l1.Length * 0.095) + 0.65)
            $sungDur = [Math]::Max(0.75, [Math]::Min(($rawGap * 0.92), $naturalDur))
            $script:CurrentLyricEndSec = $script:CurrentLyricStartSec + $sungDur
        }

        $lyricLine1.Text = $l1; $lyricLine2.Text = $l2
        $subLine1.Text   = $l1; $subLine2.Text   = $l2
        if ($useWords) {
            $wt = if ($script:CurrentLyrics[$idx].PSObject.Properties['WordTimes']) { $script:CurrentLyrics[$idx].WordTimes } else { $null }
            Build-WordFxPanels $l1 $wt
            $lyricWordPanel.Visibility = [System.Windows.Visibility]::Visible
            $lyricLine1.Visibility     = [System.Windows.Visibility]::Collapsed
            $subWordPanel.Visibility   = [System.Windows.Visibility]::Visible
            $subLine1.Visibility       = [System.Windows.Visibility]::Collapsed
            $script:LastActiveWordIdx = 0
            Highlight-ActiveLyricWord 0
        } else {
            $lyricWordPanel.Visibility = [System.Windows.Visibility]::Collapsed
            $lyricLine1.Visibility     = [System.Windows.Visibility]::Visible
            $subWordPanel.Visibility   = [System.Windows.Visibility]::Collapsed
            $subLine1.Visibility       = [System.Windows.Visibility]::Visible
        }
    }
    $subLine2.Visibility = if ([string]::IsNullOrWhiteSpace($subLine2.Text)) { [System.Windows.Visibility]::Collapsed } else { [System.Windows.Visibility]::Visible }
    Update-LyricsVisibility
    if ($script:WasPlaying -and ($script:IsCardShown -or $subtitleWindow.IsVisible)) { Start-Equalizer }

    # Smooth float-up entrance for each new line (skipped only when throttling in-game)
    if (Test-ShouldThrottleInGame) {
        $subLine1Trans.Y = 0.0; $subLine1Wrap.Opacity = 1.0
        return
    }
    $cubicOut = New-Object System.Windows.Media.Animation.CubicEase
    $cubicOut.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseOut
    if (($script:Settings.SubtitleMode -or $script:Settings.DynamicIsland) -and $subtitleWindow.IsVisible) {
        $subLine1Trans.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 9.0 0.0 210 $cubicOut))
        $subLine1Wrap.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 0.35 1.0 180 $cubicOut))
    } elseif (-not $script:IsMicroMode) {
        $lyricLine1Trans.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-EaseAnim 7.0 0.0 200 $cubicOut))
        $lyricLine1Wrap.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim 0.40 1.0 170 $cubicOut))
    }
}

function Set-SubtitleMode([bool]$Enabled) {
    $script:Settings.SubtitleMode = $Enabled
    Save-Settings
    if ($script:TraySubtitleItem) { $script:TraySubtitleItem.Checked = $Enabled }
    Update-PillHighlights
    if ($Enabled) {
        $script:LastLyricIndex = -99
        if ($script:CurrentLyrics.Count -eq 0) {
            $script:CurrentLyricsTrack = ''
            $state = Get-SpotifyState
            if ($state.Connected) { Request-LyricsForTrack $state.Title $state.Artist $state.TrackKey }
        }
        Render-ProgressFromTimeline
    }
    Update-LyricsVisibility
}

$subtitleModeRow.Add_MouseLeftButtonDown({ param($s, $e); $e.Handled = $true; Set-SubtitleMode (-not $script:Settings.SubtitleMode) })

function Set-ShowLyrics([bool]$Enabled) {
    $script:Settings.ShowLyrics = $Enabled
    Save-Settings
    if ($script:TrayLyricsItem) { $script:TrayLyricsItem.Checked = $Enabled }
    Update-PillHighlights
    if ($Enabled) {
        $script:CurrentLyricsTrack = ''
        $state = Get-SpotifyState
        if ($state.Connected) { Request-LyricsForTrack $state.Title $state.Artist $state.TrackKey }
    }
    Update-LyricsVisibility
}

$lyricsToggleRow.Add_MouseLeftButtonDown({ param($s, $e); $e.Handled = $true; Set-ShowLyrics (-not $script:Settings.ShowLyrics) })

function Set-GameMode([bool]$Enabled) {
    $script:Settings.GameModeLowGpu = $Enabled
    Save-Settings
    Apply-ProcessPriority
    Update-BeatTimerCadence
    if ($script:TrayGameModeItem) { $script:TrayGameModeItem.Checked = $Enabled }
    Stop-Equalizer
    if ($script:WasPlaying -and ($script:IsCardShown -or $subtitleWindow.IsVisible)) { Start-Equalizer }
    Update-PillHighlights
}

$smoothInGameCard.Add_MouseLeftButtonDown({
    param($s, $e)
    $e.Handled = $true
    $script:Settings.SmoothInGameFx = -not $script:Settings.SmoothInGameFx
    if ($script:Settings.SmoothInGameFx -and $script:Settings.GameModeLowGpu) {
        $script:Settings.GameModeLowGpu = $false
        if ($script:TrayGameModeItem) { $script:TrayGameModeItem.Checked = $false }
    }
    Save-Settings
    Apply-ProcessPriority
    Update-BeatTimerCadence
    Update-PillHighlights
})
$prioEcoBtn.Add_Click({ Set-ResourcePriority 'Eco' })
$prioNormalBtn.Add_Click({ Set-ResourcePriority 'Normal' })
$prioHighBtn.Add_Click({ Set-ResourcePriority 'High' })

function Set-ClickThrough([bool]$Enabled) {
    $script:Settings.ClickThrough = $Enabled
    if (-not $Enabled -and $script:Settings.AutoClickThrough) {
        $script:Settings.AutoClickThrough = $false
        if ($script:TrayAutoClickItem) { $script:TrayAutoClickItem.Checked = $false }
    }
    Save-Settings
    if ($script:TrayClickThroughItem) { $script:TrayClickThroughItem.Checked = $Enabled }
    Update-EffectiveClickThrough
    Update-PillHighlights
}

function Set-DynamicIsland([bool]$Enabled) {
    $script:Settings.DynamicIsland = $Enabled
    Save-Settings
    if ($script:TrayIslandItem) { $script:TrayIslandItem.Checked = $Enabled }
    if (-not $Enabled -and $script:IsMicroMode) { Exit-MicroPill }
    Update-LyricsVisibility
    Update-PillHighlights
}

function Set-AutoClickThrough([bool]$Enabled) {
    $script:Settings.AutoClickThrough = $Enabled
    Save-Settings
    if ($script:TrayAutoClickItem) { $script:TrayAutoClickItem.Checked = $Enabled }
    Update-EffectiveClickThrough
    Update-PillHighlights
}

function Set-ClickThroughMode([string]$Mode) {
    switch ($Mode) {
        'Always' { $script:Settings.AutoClickThrough = $false; $script:Settings.ClickThrough = $true }
        'Auto'   { $script:Settings.AutoClickThrough = $true;  $script:Settings.ClickThrough = $false }
        default  { $script:Settings.AutoClickThrough = $false; $script:Settings.ClickThrough = $false }
    }
    Save-Settings
    if ($script:TrayClickModeItem) {
        $script:TrayClickModeItem.Text = if ($script:Settings.ClickThrough) { 'Click-Through: Always (click to cycle)' } elseif ($script:Settings.AutoClickThrough) { 'Click-Through: Auto in Games (click to cycle)' } else { 'Click-Through: OFF (click to cycle)' }
    }
    Update-EffectiveClickThrough
    Update-PillHighlights
}

function Cycle-ClickThroughMode {
    if (-not $script:Settings.ClickThrough -and -not $script:Settings.AutoClickThrough) {
        Set-ClickThroughMode 'Auto'
    } elseif ($script:Settings.AutoClickThrough -and -not $script:Settings.ClickThrough) {
        Set-ClickThroughMode 'Always'
    } else {
        Set-ClickThroughMode 'Off'
    }
}

$dynamicIslandRow.Add_MouseLeftButtonDown({ param($s, $e); $e.Handled = $true; Set-DynamicIsland (-not $script:Settings.DynamicIsland) })
$clickOffBtn.Add_Click({ Set-ClickThroughMode 'Off' })
$clickAutoBtn.Add_Click({ Set-ClickThroughMode 'Auto' })
$clickAlwaysBtn.Add_Click({ Set-ClickThroughMode 'Always' })
$gameModeCard.Add_MouseLeftButtonDown({
    param($s, $e)
    $e.Handled = $true
    Set-GameMode (-not $script:Settings.GameModeLowGpu)
})

# Full RGB Color Picker & Hex Input for Accent Color and Lyrics Color
function Open-FullColorPicker([string]$InitialHex) {
    $dlg = New-Object System.Windows.Forms.ColorDialog
    $dlg.FullOpen = $true
    $dlg.AnyColor = $true
    try {
        $c = Convert-HexToColor $InitialHex
        $dlg.Color = [System.Drawing.Color]::FromArgb($c.R, $c.G, $c.B)
    } catch {}
    if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $picked = $dlg.Color
        return ('#{0:X2}{1:X2}{2:X2}' -f $picked.R, $picked.G, $picked.B)
    }
    return $null
}

$accentPickerBtn.Add_Click({
    $hex = Open-FullColorPicker $script:ActiveAccentHex
    if ($hex) { Apply-AccentColor $hex }
})

$accentHexBox.Add_KeyDown({
    param($s, $e)
    if ($e.Key -eq [System.Windows.Input.Key]::Enter) {
        $val = $accentHexBox.Text.Trim()
        if ($val -match '^[0-9A-Fa-f]{6}$') { $val = "#$val" }
        if ($val -match '^#[0-9A-Fa-f]{6}$') { Apply-AccentColor $val.ToUpper() }
    }
})
$accentHexBox.Add_LostFocus({
    $val = $accentHexBox.Text.Trim()
    if ($val -match '^[0-9A-Fa-f]{6}$') { $val = "#$val" }
    if ($val -match '^#[0-9A-Fa-f]{6}$') { Apply-AccentColor $val.ToUpper() }
    else { $accentHexBox.Text = $script:ActiveAccentHex }
})

$textPickerBtn.Add_Click({
    $cur = if ($script:Settings.TextColor -eq 'Auto') { $script:ActiveAccentHex } else { $script:Settings.TextColor }
    $hex = Open-FullColorPicker $cur
    if ($hex) { Apply-TextColor $hex }
})

$textHexBox.Add_KeyDown({
    param($s, $e)
    if ($e.Key -eq [System.Windows.Input.Key]::Enter) {
        $val = $textHexBox.Text.Trim()
        if ($val -match '^[0-9A-Fa-f]{6}$') { $val = "#$val" }
        if ($val -match '^#[0-9A-Fa-f]{6}$') { Apply-TextColor $val.ToUpper() }
    }
})
$textHexBox.Add_LostFocus({
    $val = $textHexBox.Text.Trim()
    if ($val -match '^[0-9A-Fa-f]{6}$') { $val = "#$val" }
    if ($val -match '^#[0-9A-Fa-f]{6}$') { Apply-TextColor $val.ToUpper() }
    else { $textHexBox.Text = if ($script:Settings.TextColor -eq 'Auto') { $script:ActiveAccentHex } else { $script:Settings.TextColor } }
})

# Auto-Hide Duration Slider (1s .. 60s on slider, or type any 1..300 seconds in box!)
$script:IsDraggingHideDelay = $false

function Apply-HideDelay([int]$Seconds) {
    $clamped = [Math]::Min(300, [Math]::Max(1, $Seconds))
    $script:Settings.AutoHideSeconds = $clamped
    $script:AutoHideMs = $clamped * 1000
    Save-Settings
    $norm = [Math]::Min(1.0, [Math]::Max(0.0, ($clamped - 1.0) / 59.0))
    $trackW = $hideDelayHitArea.ActualWidth; if ($trackW -le 0) { $trackW = 210.0 }
    $px = $trackW * $norm
    $hideDelayFill.Width = $px
    $hideDelayDot.Margin = [System.Windows.Thickness]::new(($px - 5.0), 0, 0, 0)
    if (-not $hideDelayBox.IsFocused) { $hideDelayBox.Text = "$clamped" }
}

function Update-HideDelayFromMouse($MouseArgs) {
    $trackW = $hideDelayHitArea.ActualWidth; if ($trackW -le 0) { return }
    $norm = [Math]::Min(1.0, [Math]::Max(0.0, $MouseArgs.GetPosition($hideDelayHitArea).X / $trackW))
    Apply-HideDelay ([int][Math]::Round(1 + ($norm * 59)))
}

function Complete-HideDelayDrag {
    if (-not $script:IsDraggingHideDelay) { return }
    $script:IsDraggingHideDelay = $false
    if ($hideDelayHitArea.IsMouseCaptured) { $hideDelayHitArea.ReleaseMouseCapture() }
}

$hideDelayHitArea.Add_MouseLeftButtonDown({ param($s, $e); $e.Handled = $true; $script:IsDraggingHideDelay = $true; $null = $hideDelayHitArea.CaptureMouse(); Update-HideDelayFromMouse $e })
$hideDelayHitArea.Add_MouseMove({ param($s, $e); if ($script:IsDraggingHideDelay) { Update-HideDelayFromMouse $e } })
$hideDelayHitArea.Add_MouseLeftButtonUp({ param($s, $e); $e.Handled = $true; Complete-HideDelayDrag })
$hideDelayHitArea.Add_LostMouseCapture({ Complete-HideDelayDrag })
$hideDelayHitArea.Add_SizeChanged({ Apply-HideDelay $script:Settings.AutoHideSeconds })

$hideDelayBox.Add_KeyDown({
    param($s, $e)
    if ($e.Key -eq [System.Windows.Input.Key]::Enter) {
        $n = 0
        if ([int]::TryParse($hideDelayBox.Text.Trim(), [ref]$n)) { Apply-HideDelay $n }
    }
})
$hideDelayBox.Add_LostFocus({
    $n = 0
    if ([int]::TryParse($hideDelayBox.Text.Trim(), [ref]$n)) { Apply-HideDelay $n }
    else { $hideDelayBox.Text = "$($script:Settings.AutoHideSeconds)" }
})

# Opacity slider (15% .. 100% for subtle gaming HUD blending)
$script:IsDraggingOpacity = $false
function Apply-CardOpacity([double]$OpacityVal) {
    $clamped = [Math]::Min(1.0, [Math]::Max(0.15, $OpacityVal))
    $script:Settings.CardOpacity = $clamped
    Save-Settings
    if ($script:IsCardShown) {
        $animRoot.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null)
        $animRoot.Opacity = $clamped
    }
    $subtitleWindow.Opacity = $clamped
    $norm = ($clamped - 0.15) / 0.85
    $trackW = $opacityHitArea.ActualWidth; if ($trackW -le 0) { $trackW = 240.0 }
    $px = $trackW * $norm
    $opacityFill.Width = $px
    $opacityDot.Margin = [System.Windows.Thickness]::new(($px - 5.0), 0, 0, 0)
    $opacityPercentText.Text = "$([int][Math]::Round($clamped * 100))%"
}
function Update-OpacityFromMouse($MouseArgs) {
    $trackW = $opacityHitArea.ActualWidth; if ($trackW -le 0) { return }
    $norm = [Math]::Min(1.0, [Math]::Max(0.0, $MouseArgs.GetPosition($opacityHitArea).X / $trackW))
    Apply-CardOpacity (0.15 + ($norm * 0.85))
}
function Complete-OpacityDrag {
    if (-not $script:IsDraggingOpacity) { return }
    $script:IsDraggingOpacity = $false
    if ($opacityHitArea.IsMouseCaptured) { $opacityHitArea.ReleaseMouseCapture() }
}
$opacityHitArea.Add_MouseLeftButtonDown({ param($s, $e); $e.Handled = $true; $script:IsDraggingOpacity = $true; $null = $opacityHitArea.CaptureMouse(); Update-OpacityFromMouse $e })
$opacityHitArea.Add_MouseMove({ param($s, $e); if ($script:IsDraggingOpacity) { Update-OpacityFromMouse $e } })
$opacityHitArea.Add_MouseLeftButtonUp({ param($s, $e); $e.Handled = $true; Complete-OpacityDrag })
$opacityHitArea.Add_LostMouseCapture({ Complete-OpacityDrag })
$opacityHitArea.Add_SizeChanged({ Apply-CardOpacity $script:Settings.CardOpacity })

# Universal Background Tint Slider (0% = fully clear .. 100% = solid, works on ALL card styles)
$script:IsDraggingTint = $false

function Update-TintVisual {
    $norm = [Math]::Min(1.0, [Math]::Max(0.0, [double]$script:Settings.TransparentTint))
    $trackW = $tintHitArea.ActualWidth; if ($trackW -le 0) { $trackW = 240.0 }
    $px = $trackW * $norm
    $tintFill.Width = $px
    $tintDot.Margin = [System.Windows.Thickness]::new(($px - 5.0), 0, 0, 0)
    $tintPercentText.Text = "$([int][Math]::Round($norm * 100))%"
}

function Apply-TransparentTint([double]$TintVal) {
    $clamped = [Math]::Min(1.0, [Math]::Max(0.0, $TintVal))
    $script:Settings.TransparentTint = $clamped
    Save-Settings
    Apply-ProcessPriority
Update-BeatTimerCadence
Apply-CardTheme $script:Settings.CardTheme
}

function Update-TintFromMouse($MouseArgs) {
    $trackW = $tintHitArea.ActualWidth; if ($trackW -le 0) { return }
    $norm = [Math]::Min(1.0, [Math]::Max(0.0, $MouseArgs.GetPosition($tintHitArea).X / $trackW))
    Apply-TransparentTint $norm
}

function Complete-TintDrag {
    if (-not $script:IsDraggingTint) { return }
    $script:IsDraggingTint = $false
    if ($tintHitArea.IsMouseCaptured) { $tintHitArea.ReleaseMouseCapture() }
}

$script:IsDraggingBassScale = $false
function Update-BassScaleVisual {
    $norm = [Math]::Min(1.0, [Math]::Max(0.0, [double]$script:Settings.BassFxScale))
    $trackW = $bassScaleHitArea.ActualWidth; if ($trackW -le 0) { $trackW = 240.0 }
    $px = $trackW * $norm
    $bassScaleFill.Width = $px
    $bassScaleDot.Margin = [System.Windows.Thickness]::new(($px - 5.0), 0, 0, 0)
    $bassScalePercentText.Text = "$([int][Math]::Round($norm * 100))%"
}
function Apply-BassFxScale([double]$Val) {
    $script:Settings.BassFxScale = [Math]::Round([Math]::Min(1.0, [Math]::Max(0.0, $Val)), 2)
    Save-Settings
    Update-BassScaleVisual
}
function Update-BassScaleFromMouse($MouseArgs) {
    $trackW = $bassScaleHitArea.ActualWidth; if ($trackW -le 0) { return }
    $norm = [Math]::Min(1.0, [Math]::Max(0.0, $MouseArgs.GetPosition($bassScaleHitArea).X / $trackW))
    Apply-BassFxScale $norm
}
function Complete-BassScaleDrag {
    if (-not $script:IsDraggingBassScale) { return }
    $script:IsDraggingBassScale = $false
    if ($bassScaleHitArea.IsMouseCaptured) { $bassScaleHitArea.ReleaseMouseCapture() }
    if ($script:Settings.DrumHitFx -and $script:Settings.BassFxScale -gt 0.02) { Trigger-DrumHitFx 0.9 -Force }
}
$bassScaleHitArea.Add_MouseLeftButtonDown({ param($s, $e); $e.Handled = $true; $script:IsDraggingBassScale = $true; $null = $bassScaleHitArea.CaptureMouse(); Update-BassScaleFromMouse $e })
$bassScaleHitArea.Add_MouseMove({ param($s, $e); if ($script:IsDraggingBassScale) { Update-BassScaleFromMouse $e } })
$bassScaleHitArea.Add_MouseLeftButtonUp({ param($s, $e); $e.Handled = $true; Complete-BassScaleDrag })
$bassScaleHitArea.Add_LostMouseCapture({ Complete-BassScaleDrag })
$bassScaleHitArea.Add_SizeChanged({ Update-BassScaleVisual })

$tintHitArea.Add_MouseLeftButtonDown({ param($s, $e); $e.Handled = $true; $script:IsDraggingTint = $true; $null = $tintHitArea.CaptureMouse(); Update-TintFromMouse $e })
$tintHitArea.Add_MouseMove({ param($s, $e); if ($script:IsDraggingTint) { Update-TintFromMouse $e } })
$tintHitArea.Add_MouseLeftButtonUp({ param($s, $e); $e.Handled = $true; Complete-TintDrag })
$tintHitArea.Add_LostMouseCapture({ Complete-TintDrag })
$tintHitArea.Add_SizeChanged({ Update-TintVisual })

# Real Song Progress Bar + Mouse-Capture Seeking
$script:IsSeekingProgress = $false
$script:SeekRatio         = 0.0
$script:TrackDuration     = [TimeSpan]::Zero
$script:TrackBasePosition = [TimeSpan]::Zero
$script:TrackBaseTimeUtc  = [DateTimeOffset]::UtcNow

function Set-ProgressBarVisual([double]$Ratio) {
    $clamped = [Math]::Min(1.0, [Math]::Max(0.0, $Ratio))
    $trackW = $progressHitArea.ActualWidth; if ($trackW -le 0) { $trackW = 324.0 }
    $px = $trackW * $clamped
    $progressFill.Width = $px
    $progressDot.Margin = [System.Windows.Thickness]::new(($px - 8.0), 0, 0, 0)
}

$script:ApiClockAnchoredUtc = [DateTimeOffset]::MinValue

function Sync-SpotifyTimeline($Session, [switch]$Force) {
    if ($null -eq $Session -or $script:IsSeekingProgress) { return }
    try {
        $tl = $Session.GetTimelineProperties()
        if ($null -eq $tl) { return }
        $script:TrackDuration = $tl.EndTime
        # Never let stale SMTC LastUpdatedTime overwrite a fresh Spotify Web API millisecond anchor (unless user seeked >1.8s or -Force)!
        $hasFreshApiAnchor = (([DateTimeOffset]::UtcNow - $script:ApiClockAnchoredUtc).TotalSeconds -lt 25.0)
        $smtcEstSec = $tl.Position.TotalSeconds + ([DateTimeOffset]::UtcNow - $tl.LastUpdatedTime).TotalSeconds
        $curEstSec  = Get-RawSongSecond
        $userSeeked = ([Math]::Abs($smtcEstSec - $curEstSec) -gt 1.8)
        if ($Force -or -not $hasFreshApiAnchor -or $userSeeked) {
            if ($userSeeked) { $script:ApiClockAnchoredUtc = [DateTimeOffset]::MinValue; $script:AutoTrackOffsetSec = 0.0 }
            $script:TrackBasePosition = $tl.Position
            $script:TrackBaseTimeUtc  = $tl.LastUpdatedTime
        }
        Render-ProgressFromTimeline
    } catch {}
}

function Render-ProgressFromTimeline {
    if ($script:IsSeekingProgress) { return }
    $dur = $script:TrackDuration
    if ($script:IsCardShown -and -not $script:IsMicroMode) {
        if ($dur.TotalSeconds -le 0) {
            Set-ProgressBarVisual 0.0; $elapsedTimeText.Text = '0:00'; $totalTimeText.Text = '0:00'; return
        }
        $pos = $script:TrackBasePosition
        if ($script:WasPlaying) {
            $delta = ([DateTimeOffset]::UtcNow - $script:TrackBaseTimeUtc)
            if ($delta.TotalSeconds -gt 0 -and $delta.TotalSeconds -lt 3600) { $pos = $pos.Add($delta) }
        }
        if ($pos -gt $dur) { $pos = $dur }
        if ($pos -lt [TimeSpan]::Zero) { $pos = [TimeSpan]::Zero }
        Set-ProgressBarVisual ($pos.TotalSeconds / $dur.TotalSeconds)
        $elapsedTimeText.Text = Format-TimeSpanShort $pos
        $totalTimeText.Text   = Format-TimeSpanShort $dur
    }
    Render-LyricsAtSecond (Get-LiveSongSecond)
}

function Update-SeekFromMouse($MouseArgs) {
    $trackW = $progressHitArea.ActualWidth; if ($trackW -le 0) { return }
    $script:SeekRatio = [Math]::Min(1.0, [Math]::Max(0.0, $MouseArgs.GetPosition($progressHitArea).X / $trackW))
    Set-ProgressBarVisual $script:SeekRatio
    if ($script:TrackDuration.TotalSeconds -gt 0) {
        $elapsedTimeText.Text = Format-TimeSpanShort ([TimeSpan]::FromSeconds($script:SeekRatio * $script:TrackDuration.TotalSeconds))
    }
}

function Complete-Seek {
    if (-not $script:IsSeekingProgress) { return }
    $script:IsSeekingProgress = $false
    if ($progressHitArea.IsMouseCaptured) { $progressHitArea.ReleaseMouseCapture() }
    if ($script:TrackDuration.TotalSeconds -gt 0) {
        $targetTicks = [long]($script:SeekRatio * $script:TrackDuration.Ticks)
        $script:TrackBasePosition = [TimeSpan]::FromTicks($targetTicks)
        $script:TrackBaseTimeUtc = [DateTimeOffset]::UtcNow
        Invoke-SpotifyCommand 'Seek' $targetTicks
    }
    if (-not $script:Settings.IsPinned -and -not $script:IsHovering -and -not $script:IsCustomizing) { Start-AutoHideBar $script:AutoHideMs }
}

$progressHitArea.Add_MouseLeftButtonDown({ param($s, $e); $e.Handled = $true; $script:IsSeekingProgress = $true; Pause-AutoHideBar; $null = $progressHitArea.CaptureMouse(); Update-SeekFromMouse $e })
$progressHitArea.Add_MouseMove({ param($s, $e); if ($script:IsSeekingProgress) { Update-SeekFromMouse $e } })
$progressHitArea.Add_MouseLeftButtonUp({ param($s, $e); $e.Handled = $true; Complete-Seek })
$progressHitArea.Add_LostMouseCapture({ Complete-Seek })
$progressHitArea.Add_SizeChanged({ Render-ProgressFromTimeline })

# Inline Spotify Volume Bar (controls Spotify's real in-app slider via OAuth API when connected, with Core Audio fallback)
$script:IsDraggingVolume   = $false
$script:CurrentVolRatio    = 1.0
$script:LastApiVolSentTime = [DateTime]::MinValue

function Invoke-SpotifyApiConnectToggle {
    if (Test-SpotifyApiConnected) {
        $ans = [System.Windows.MessageBox]::Show(
            'Spotify In-App Volume is currently connected. Do you want to disconnect it?',
            'Spotify Mini Player',
            [System.Windows.MessageBoxButton]::YesNo,
            [System.Windows.MessageBoxImage]::Question
        )
        if ($ans -eq [System.Windows.MessageBoxResult]::Yes) {
            Disconnect-SpotifyAuth
            Update-PillHighlights
            if ($script:TraySpotifyApiItem) { $script:TraySpotifyApiItem.Text = 'Connect Spotify In-App Volume...' }
            Sync-SpotifyVolume
        }
    } else {
        Pause-AutoHideBar
        $ok = Show-SpotifyConnectDialog
        Update-PillHighlights
        if ($ok) {
            if ($script:TraySpotifyApiItem) { $script:TraySpotifyApiItem.Text = 'Spotify In-App Volume: Connected (Disconnect)' }
            Sync-SpotifyVolume
        }
    }
}

$spotifyApiPill.Add_Click({ Invoke-SpotifyApiConnectToggle })

function Set-VolumeBarVisual([double]$Ratio, [bool]$Muted = $false) {
    $clamped = [Math]::Min(1.0, [Math]::Max(0.0, $Ratio))
    $script:CurrentVolRatio = $clamped
    $trackW = $volumeHitArea.ActualWidth; if ($trackW -le 0) { $trackW = 90.0 }
    $px = $trackW * $clamped
    $volumeFill.Width = $px
    $volumeDot.Margin = [System.Windows.Thickness]::new(($px - 4.5), 0, 0, 0)
    $pct = [int][Math]::Round($clamped * 100)
    $volumePercentText.Text = "$pct%"
    $volOnGlyph.Visibility   = if ($Muted -or $pct -eq 0) { [System.Windows.Visibility]::Collapsed } else { [System.Windows.Visibility]::Visible }
    $volMuteGlyph.Visibility = if ($Muted -or $pct -eq 0) { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
}

function Update-SpotifyExtraControlsUI {
    $accentBrush = New-HexBrush $script:ActiveAccentHex
    $idleBrush   = New-HexBrush '#FFFFFF' 175

    $liked = [bool]$script:CurrentTrackLiked
    $heartOutline.Visibility = if ($liked) { [System.Windows.Visibility]::Collapsed } else { [System.Windows.Visibility]::Visible }
    $heartFilled.Visibility  = if ($liked) { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
    $likeBtn.ToolTip         = if ($liked) { 'Remove from Liked Songs' } else { 'Save to Liked Songs' }

    $shuffleBtn.Foreground = if ($script:CurrentShuffle) { $accentBrush } else { $idleBrush }
    $shuffleBtn.ToolTip    = if ($script:CurrentShuffle) { 'Shuffle: ON' } else { 'Shuffle: OFF' }

    $rep = $script:CurrentRepeat
    $repeatBtn.Foreground      = if ($rep -and $rep -ne 'off') { $accentBrush } else { $idleBrush }
    $repeatOneBadge.Visibility = if ($rep -eq 'track') { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
    $repeatBtn.ToolTip         = switch ($rep) { 'track' { 'Repeat: One' } 'context' { 'Repeat: All' } default { 'Repeat: OFF' } }
}

$script:LastSyncedApiVol = -1

function Sync-SpotifyVolume {
    if ($script:IsDraggingVolume) { return }
    if ((Get-Command Test-SpotifyApiConnected -ErrorAction SilentlyContinue) -and (Test-SpotifyApiConnected)) {
        # 100% non-blocking async API sync (zero UI thread freeze!)
        Start-AsyncSpotifyPlayerSync
        return
    }
    $vol = [SpotifyAudioMixer]::GetVolume()
    if ($vol -lt 0) { Set-VolumeBarVisual $script:CurrentVolRatio $false; return }
    $muted = [SpotifyAudioMixer]::GetMute()
    $ratio = if ($muted) { 0.0 } else { [double]$vol }
    Set-VolumeBarVisual $ratio $muted
}

$likeBtn.Add_Click({
    if (-not ((Get-Command Test-SpotifyApiConnected -ErrorAction SilentlyContinue) -and (Test-SpotifyApiConnected))) {
        Invoke-SpotifyApiConnectToggle
        return
    }
    if ($script:NeedsLibraryReauth) {
        Pause-AutoHideBar
        $ok = Show-SpotifyConnectDialog
        if ($ok) { $script:NeedsLibraryReauth = $false; Sync-SpotifyVolume }
        return
    }
    if ($script:CurrentTrackId) {
        $nextLiked = -not $script:CurrentTrackLiked
        Send-AsyncSpotifyTrackSaved $script:CurrentTrackId $nextLiked
        Update-SpotifyExtraControlsUI
    } else {
        Start-AsyncSpotifyPlayerSync
    }
})

$shuffleBtn.Add_Click({
    if (-not ((Get-Command Test-SpotifyApiConnected -ErrorAction SilentlyContinue) -and (Test-SpotifyApiConnected))) {
        Invoke-SpotifyApiConnectToggle
        return
    }
    $next = -not $script:CurrentShuffle
    $script:CurrentShuffle = $next
    Update-SpotifyExtraControlsUI
    $flag = if ($next) { 'true' } else { 'false' }
    Send-AsyncSpotifyPut "https://api.spotify.com/v1/me/player/shuffle?state=$flag"
})

$repeatBtn.Add_Click({
    if (-not ((Get-Command Test-SpotifyApiConnected -ErrorAction SilentlyContinue) -and (Test-SpotifyApiConnected))) {
        Invoke-SpotifyApiConnectToggle
        return
    }
    $next = switch ($script:CurrentRepeat) { 'off' { 'context' } 'context' { 'track' } default { 'off' } }
    $script:CurrentRepeat = $next
    Update-SpotifyExtraControlsUI
    Send-AsyncSpotifyPut "https://api.spotify.com/v1/me/player/repeat?state=$next"
})

# Delayed 1.5s sync after track changes so Spotify Web API catches up and accurately lights up already-favorited songs
$script:DelayedApiSyncTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:DelayedApiSyncTimer.Interval = [TimeSpan]::FromMilliseconds(1500)
$script:DelayedApiSyncTimer.Add_Tick({
    $script:DelayedApiSyncTimer.Stop()
    Sync-SpotifyVolume
})

function Apply-VolumeRatio([double]$Ratio, [switch]$ForceApi) {
    $pct = [int][Math]::Round([Math]::Min(1.0, [Math]::Max(0.0, $Ratio)) * 100)
    if ((Get-Command Test-SpotifyApiConnected -ErrorAction SilentlyContinue) -and (Test-SpotifyApiConnected)) {
        $elapsed = ([DateTime]::UtcNow - $script:LastApiVolSentTime).TotalMilliseconds
        if ($ForceApi -or $elapsed -ge 160) {
            $script:LastApiVolSentTime = [DateTime]::UtcNow
            if ($pct -gt 0) { $script:LastNonZeroApiVol = $pct }
            Send-AsyncSpotifyPut "https://api.spotify.com/v1/me/player/volume?volume_percent=$pct"
        }
        return
    }
    $null = [SpotifyAudioMixer]::SetVolume([float]($pct / 100.0))
}

function Update-VolumeFromMouse($MouseArgs) {
    $trackW = $volumeHitArea.ActualWidth; if ($trackW -le 0) { return }
    $ratio = [Math]::Min(1.0, [Math]::Max(0.0, $MouseArgs.GetPosition($volumeHitArea).X / $trackW))
    Set-VolumeBarVisual $ratio ($ratio -le 0.005)
    Apply-VolumeRatio $ratio
}

function Complete-VolumeDrag {
    if (-not $script:IsDraggingVolume) { return }
    $script:IsDraggingVolume = $false
    if ($volumeHitArea.IsMouseCaptured) { $volumeHitArea.ReleaseMouseCapture() }
    Apply-VolumeRatio $script:CurrentVolRatio -ForceApi
    if (-not $script:Settings.IsPinned -and -not $script:IsHovering -and -not $script:IsCustomizing) { Start-AutoHideBar $script:AutoHideMs }
}

$volumeHitArea.Add_MouseLeftButtonDown({ param($s, $e); $e.Handled = $true; $script:IsDraggingVolume = $true; Pause-AutoHideBar; $null = $volumeHitArea.CaptureMouse(); Update-VolumeFromMouse $e })
$volumeHitArea.Add_MouseMove({ param($s, $e); if ($script:IsDraggingVolume) { Update-VolumeFromMouse $e } })
$volumeHitArea.Add_MouseLeftButtonUp({ param($s, $e); $e.Handled = $true; Complete-VolumeDrag })
$volumeHitArea.Add_LostMouseCapture({ Complete-VolumeDrag })
$volumeHitArea.Add_SizeChanged({ Sync-SpotifyVolume })
$muteBtn.Add_Click({
    if ((Get-Command Test-SpotifyApiConnected -ErrorAction SilentlyContinue) -and (Test-SpotifyApiConnected)) {
        $target = if ($script:CurrentVolRatio -gt 0.01) { 0 } else { [Math]::Max(15, $script:LastNonZeroApiVol) }
        Set-VolumeBarVisual ($target / 100.0) ($target -eq 0)
        Send-AsyncSpotifyPut "https://api.spotify.com/v1/me/player/volume?volume_percent=$target"
        return
    }
    $null = [SpotifyAudioMixer]::ToggleMute()
    Sync-SpotifyVolume
})

# Update UI from Spotify State
function Update-WidgetUI($State, [switch]$AnimateChange) {
    $titleText.Text = $State.Title; $titleText.ToolTip = "$($State.Title) — Click to open in Spotify"
    $artistText.Text = $State.Artist; $artistText.ToolTip = "$($State.Artist) — Click to open artist in Spotify"
    $microPillText.Text = "$($State.Title) — $($State.Artist)"

    if ($State.IsPlaying) {
        $playGlyph.Visibility  = [System.Windows.Visibility]::Collapsed
        $pauseGlyph.Visibility = [System.Windows.Visibility]::Visible
        Start-Equalizer
    } else {
        $playGlyph.Visibility  = [System.Windows.Visibility]::Visible
        $pauseGlyph.Visibility = [System.Windows.Visibility]::Collapsed
        Stop-Equalizer
    }

    if ($State.TrackKey -ne $script:LastArtworkKey) {
        $script:LastArtworkKey = $State.TrackKey
        $artData = Get-ArtworkData $State.Thumbnail
        if ($null -ne $artData -and $null -ne $artData.Image) {
            $mainArtBrush.ImageSource  = $artData.Image
            $microArtBrush.ImageSource = $artData.Image
            $backdropImage.Source      = if ($artData.PSObject.Properties['BlurImage'] -and $artData.BlurImage) { $artData.BlurImage } else { $artData.Image }
            $artPlaceholder.Visibility = [System.Windows.Visibility]::Collapsed
            $script:AlbumAccentHex = $artData.AccentHex
            if ($script:Settings.AccentColor -eq 'Auto') {
                Apply-AccentColor 'Auto'
            }
        } else {
            $mainArtBrush.ImageSource  = $null
            $microArtBrush.ImageSource = $null
            $backdropImage.Source      = $null
            $artPlaceholder.Visibility = [System.Windows.Visibility]::Visible
        }
        if ($AnimateChange -and $script:IsCardShown) { Play-TrackChangeAnimation }
    }
}

# Clickable Artist & Song Title -> Open directly in Spotify Desktop app
$artistText.Add_MouseEnter({ $artistText.TextDecorations = [System.Windows.TextDecorations]::Underline })
$artistText.Add_MouseLeave({ $artistText.TextDecorations = $null })
$artistText.Add_MouseLeftButtonDown({ param($s, $e); $e.Handled = $true })
$artistText.Add_MouseLeftButtonUp({
    param($s, $e)
    $e.Handled = $true
    $artist = ($artistText.Text -split ',')[0].Trim()
    if ($artist -and $artist -ne 'Waiting for Spotify...' -and $artist -ne 'Open Spotify on your PC') {
        try { Start-Process "spotify:search:$([Uri]::EscapeDataString($artist))" } catch {}
    }
})

$titleText.Add_MouseEnter({ $titleText.TextDecorations = [System.Windows.TextDecorations]::Underline })
$titleText.Add_MouseLeave({ $titleText.TextDecorations = $null })
$titleText.Add_MouseLeftButtonDown({ param($s, $e); $e.Handled = $true })
$titleText.Add_MouseLeftButtonUp({
    param($s, $e)
    $e.Handled = $true
    $title = $titleText.Text.Trim()
    $artist = ($artistText.Text -split ',')[0].Trim()
    if ($title -and $title -ne 'Spotify Mini Player' -and $title -ne 'Spotify not playing') {
        try { Start-Process "spotify:search:$([Uri]::EscapeDataString("$title $artist"))" } catch {}
    }
})

# Window Drag & Smooth Hover-Reveal (also expands Dynamic Island Micro Pill on hover!)
$window.Add_MouseLeftButtonDown({
    param($s, $e)
    $src = $e.OriginalSource
    while ($null -ne $src) {
        if ($src -is [System.Windows.Controls.Primitives.ButtonBase] -or $src -is [System.Windows.Controls.TextBox] -or $src -eq $artistText -or $src -eq $titleText) { return }
        $src = [System.Windows.Media.VisualTreeHelper]::GetParent($src)
    }
    $script:IsDraggingWidget = $true
    $wasEq = $script:EqRunning
    if ($wasEq) { Stop-Equalizer }
    try {
        $window.DragMove()
        $script:Settings.HasCustomPos = $true
        $script:Settings.CustomLeft   = [Math]::Round($window.Left, 1)
        $script:Settings.CustomTop    = [Math]::Round($window.Top, 1)
        Save-Settings
    } catch {}
    finally {
        $script:IsDraggingWidget = $false
        if ($wasEq -and $script:WasPlaying) { Start-Equalizer }
    }
})

# 200ms intentional-hover dwell timer so brief camera warps never expand the island, while custom in-game cursors open it cleanly
$script:MicroExpandTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:MicroExpandTimer.Interval = [TimeSpan]::FromMilliseconds(200)
$script:MicroExpandTimer.Add_Tick({
    $script:MicroExpandTimer.Stop()
    if ($script:IsHovering -and $script:IsMicroMode -and -not [Win32Overlay]::IsCameraLocked()) {
        Exit-MicroPill
    }
})

$window.Add_MouseEnter({
    if ([Win32Overlay]::IsCameraLocked()) { return }
    $script:IsHovering = $true
    if ($script:IsMicroMode) {
        $script:MicroExpandTimer.Stop()
        $script:MicroExpandTimer.Start()
    }
    Pause-AutoHideBar
    $quickActions.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim $quickActions.Opacity 1.0 160 $null))
    $volumeContainer.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim $volumeContainer.Opacity 1.0 160 $null))
})

$window.Add_MouseLeave({
    $script:IsHovering = $false
    $script:MicroExpandTimer.Stop()
    $qaIdle  = if ($script:Settings.CardTheme -eq 'Transparent') { 0.9 } else { 0.35 }
    $volIdle = if ($script:Settings.CardTheme -eq 'Transparent') { 0.95 } else { 0.72 }
    $quickActions.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim $quickActions.Opacity $qaIdle 220 $null))
    $volumeContainer.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-EaseAnim $volumeContainer.Opacity $volIdle 220 $null))
    if ($script:IsCardShown -and -not $script:Settings.IsPinned -and -not $script:IsCustomizing) { Start-AutoHideBar $script:AutoHideMs }
})

$customizeBtn.Add_Click({ Toggle-CustomizeDrawer })
$pinBtn.Add_Click({
    $script:Settings.IsPinned = -not $script:Settings.IsPinned
    Save-Settings; Update-PinVisuals
    if ($script:Settings.IsPinned) { Pause-AutoHideBar } elseif (-not $script:IsCustomizing) { Start-AutoHideBar $script:AutoHideMs }
})
$closeBtn.Add_Click({ $script:Settings.IsPinned = $false; Save-Settings; Update-PinVisuals; Hide-Widget })
$prevBtn.Add_Click({ Invoke-SpotifyCommand 'Previous' })
$playPauseBtn.Add_Click({ Invoke-SpotifyCommand 'PlayPause' })
$nextBtn.Add_Click({ Invoke-SpotifyCommand 'Next' })

# Startup shortcut helper
$script:StartupShortcutPath = Join-Path ([Environment]::GetFolderPath('Startup')) 'Spotify Mini Player.lnk'
$script:VbsLauncherPath = Join-Path $PSScriptRoot 'Launch Spotify Mini Player.vbs'
function Test-StartupEnabled { return Test-Path $script:StartupShortcutPath }
function Set-StartupEnabled([bool]$Enable) {
    if ($Enable) {
        $wsh = New-Object -ComObject WScript.Shell
        $sc = $wsh.CreateShortcut($script:StartupShortcutPath)
        $sc.TargetPath = 'wscript.exe'; $sc.Arguments = "`"$($script:VbsLauncherPath)`""
        $sc.WorkingDirectory = $PSScriptRoot; $sc.Description = 'Spotify Mini Player Desktop Widget'; $sc.Save()
    } elseif (Test-Path $script:StartupShortcutPath) { Remove-Item $script:StartupShortcutPath -Force }
}

# System Tray
$script:NotifyIcon = New-Object System.Windows.Forms.NotifyIcon
$script:NotifyIcon.Icon = New-TrayIcon $script:ActiveAccentHex
$script:NotifyIcon.Text = 'Spotify Mini Player'
$script:NotifyIcon.Visible = $true

$trayMenu = New-Object System.Windows.Forms.ContextMenuStrip
$showItem = $trayMenu.Items.Add('Show Mini Player')
$showItem.Add_Click({ $state = Get-SpotifyState; Update-WidgetUI $state; Show-Widget })

$customizeItem = $trayMenu.Items.Add('Customize Look & Animations...')
$customizeItem.Add_Click({ $state = Get-SpotifyState; Update-WidgetUI $state; Show-Widget -KeepOpen; if (-not $script:IsCustomizing) { Toggle-CustomizeDrawer } })

$apiMenuLabel = if ((Get-Command Test-SpotifyApiConnected -ErrorAction SilentlyContinue) -and (Test-SpotifyApiConnected)) { 'Spotify In-App Volume: Connected (Disconnect)' } else { 'Connect Spotify In-App Volume...' }
$script:TraySpotifyApiItem = $trayMenu.Items.Add($apiMenuLabel)
$script:TraySpotifyApiItem.Add_Click({ Invoke-SpotifyApiConnectToggle })

$script:TrayPinItem = New-Object System.Windows.Forms.ToolStripMenuItem('Pin on Screen')
$script:TrayPinItem.CheckOnClick = $true; $script:TrayPinItem.Checked = $script:Settings.IsPinned
$script:TrayPinItem.Add_Click({
    $script:Settings.IsPinned = $script:TrayPinItem.Checked; Save-Settings; Update-PinVisuals
    if ($script:Settings.IsPinned) { $state = Get-SpotifyState; Update-WidgetUI $state; Show-Widget -KeepOpen }
    elseif (-not $script:IsCustomizing) { Start-AutoHideBar $script:AutoHideMs }
})
$null = $trayMenu.Items.Add($script:TrayPinItem)

$autoPopupItem = New-Object System.Windows.Forms.ToolStripMenuItem('Auto-Popup on New Song')
$autoPopupItem.CheckOnClick = $true; $autoPopupItem.Checked = $script:Settings.AutoPopupEnabled
$autoPopupItem.Add_Click({ $script:Settings.AutoPopupEnabled = $autoPopupItem.Checked; Save-Settings })
$null = $trayMenu.Items.Add($autoPopupItem)

$script:TrayLyricsItem = New-Object System.Windows.Forms.ToolStripMenuItem('Show 2-Line Lyrics')
$script:TrayLyricsItem.CheckOnClick = $true; $script:TrayLyricsItem.Checked = $script:Settings.ShowLyrics
$script:TrayLyricsItem.Add_Click({ Set-ShowLyrics $script:TrayLyricsItem.Checked })
$null = $trayMenu.Items.Add($script:TrayLyricsItem)

$script:TraySubtitleItem = New-Object System.Windows.Forms.ToolStripMenuItem('Movie Subtitles Window')
$script:TraySubtitleItem.CheckOnClick = $true; $script:TraySubtitleItem.Checked = $script:Settings.SubtitleMode
$script:TraySubtitleItem.Add_Click({ Set-SubtitleMode $script:TraySubtitleItem.Checked })
$null = $trayMenu.Items.Add($script:TraySubtitleItem)

$script:TrayIslandItem = New-Object System.Windows.Forms.ToolStripMenuItem('Dynamic Island (Micro Pill)')
$script:TrayIslandItem.CheckOnClick = $true; $script:TrayIslandItem.Checked = $script:Settings.DynamicIsland
$script:TrayIslandItem.Add_Click({ Set-DynamicIsland $script:TrayIslandItem.Checked })
$null = $trayMenu.Items.Add($script:TrayIslandItem)

$clickTrayLabel = if ($script:Settings.ClickThrough) { 'Click-Through: Always (click to cycle)' } elseif ($script:Settings.AutoClickThrough) { 'Click-Through: Auto in Games (click to cycle)' } else { 'Click-Through: OFF (click to cycle)' }
$script:TrayClickModeItem = $trayMenu.Items.Add($clickTrayLabel)
$script:TrayClickModeItem.Add_Click({ Cycle-ClickThroughMode })

$script:TrayGameModeItem = New-Object System.Windows.Forms.ToolStripMenuItem('Game Mode (Low GPU)')
$script:TrayGameModeItem.CheckOnClick = $true; $script:TrayGameModeItem.Checked = $script:Settings.GameModeLowGpu
$script:TrayGameModeItem.Add_Click({ Set-GameMode $script:TrayGameModeItem.Checked })
$null = $trayMenu.Items.Add($script:TrayGameModeItem)

$animMenu = New-Object System.Windows.Forms.ToolStripMenuItem('Animation Style')
foreach ($opt in $animOptions) {
    $mi = New-Object System.Windows.Forms.ToolStripMenuItem($opt.Label)
    $mi.Tag = $opt.Key; $mi.Checked = ($script:Settings.AnimationStyle -eq $opt.Key)
    $mi.Add_Click({ param($s, $e); Set-AnimationStyle ([string]$s.Tag) -Preview })
    $script:TrayAnimItems[$opt.Key] = $mi; $null = $animMenu.DropDownItems.Add($mi)
}
$null = $trayMenu.Items.Add($animMenu)

$null = $trayMenu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
$playItem = $trayMenu.Items.Add('Play / Pause'); $playItem.Add_Click({ Invoke-SpotifyCommand 'PlayPause' })
$nextItem = $trayMenu.Items.Add('Next Track'); $nextItem.Add_Click({ Invoke-SpotifyCommand 'Next' })
$prevItem = $trayMenu.Items.Add('Previous Track'); $prevItem.Add_Click({ Invoke-SpotifyCommand 'Previous' })
$null = $trayMenu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))

$startupItem = New-Object System.Windows.Forms.ToolStripMenuItem('Start with Windows')
$startupItem.CheckOnClick = $true; $startupItem.Checked = Test-StartupEnabled
$startupItem.Add_Click({ Set-StartupEnabled $startupItem.Checked })
$null = $trayMenu.Items.Add($startupItem)

$updateItem = $trayMenu.Items.Add("Check for Updates (v$($script:AppVersion))")
$updateItem.Add_Click({ Start-UpdateCheck -Manual })

$exitItem = $trayMenu.Items.Add('Exit')
$exitItem.Add_Click({ $script:NotifyIcon.Visible = $false; $script:NotifyIcon.Dispose(); $fxWindow.Close(); $subtitleWindow.Close(); $window.Close(); [System.Windows.Application]::Current.Shutdown() })
$script:NotifyIcon.ContextMenuStrip = $trayMenu

# Live GitHub Release Auto-Updater (non-blocking async check, preserves settings.json & spotify_auth.json)
$script:PendingUpdateTask   = $null
$script:PendingUpdateManual = $false

function Start-UpdateCheck([switch]$Manual) {
    if ($null -ne $script:PendingUpdateTask) { return }
    try {
        $req = New-Object System.Net.Http.HttpRequestMessage([System.Net.Http.HttpMethod]::Get, "https://api.github.com/repos/$($script:UpdateRepo)/releases/latest")
        $req.Headers.TryAddWithoutValidation('User-Agent', "SpotifyMiniPlayer/$($script:AppVersion)") | Out-Null
        $req.Headers.TryAddWithoutValidation('Accept', 'application/vnd.github+json') | Out-Null
        $script:PendingUpdateManual = [bool]$Manual
        $script:PendingUpdateTask   = $script:HttpClient.SendAsync($req)
    } catch {
        $script:PendingUpdateTask = $null
        if ($Manual) {
            [System.Windows.Forms.MessageBox]::Show("Could not check for updates right now.`r`n$($_.Exception.Message)", 'Spotify Mini Player', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        }
    }
}

function Install-LiveUpdate([string]$NewTag) {
    try {
        $baseUrl = "https://raw.githubusercontent.com/$($script:UpdateRepo)/main"
        $files = @('SpotifyMiniPlayer.ps1', 'SpotifyOAuth.ps1', 'Launch Spotify Mini Player.vbs')
        $staged = @()
        foreach ($fname in $files) {
            $url = "$baseUrl/$([Uri]::EscapeDataString($fname))"
            $req = New-Object System.Net.Http.HttpRequestMessage([System.Net.Http.HttpMethod]::Get, $url)
            $req.Headers.TryAddWithoutValidation('User-Agent', "SpotifyMiniPlayer/$($script:AppVersion)") | Out-Null
            $resp = $script:HttpClient.SendAsync($req).Result
            if (-not $resp.IsSuccessStatusCode) { throw "Failed to download $fname (HTTP $([int]$resp.StatusCode))" }
            $bytes = $resp.Content.ReadAsByteArrayAsync().Result
            if ($null -eq $bytes -or $bytes.Length -lt 100) { throw "Downloaded $fname was unexpectedly empty." }
            $tmpPath = Join-Path $PSScriptRoot "$fname.update_tmp"
            [System.IO.File]::WriteAllBytes($tmpPath, $bytes)
            $staged += @{ Name = $fname; Tmp = $tmpPath; Dest = (Join-Path $PSScriptRoot $fname) }
        }
        # Verify the downloaded main script parses cleanly BEFORE touching any live file
        $mainTmp = ($staged | Where-Object { $_.Name -eq 'SpotifyMiniPlayer.ps1' }).Tmp
        $tk = $null; $pe = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($mainTmp, [ref]$tk, [ref]$pe)
        if ($pe -and $pe.Count -gt 0) { throw "Downloaded script had a syntax error — update aborted safely." }

        # Swap files cleanly (settings.json and spotify_auth.json are NEVER touched)
        foreach ($st in $staged) {
            [System.IO.File]::Copy($st.Tmp, $st.Dest, $true)
            Remove-Item $st.Tmp -Force -ErrorAction SilentlyContinue
        }

        $vbsPath = Join-Path $PSScriptRoot 'Launch Spotify Mini Player.vbs'
        Start-Process -FilePath 'wscript.exe' -ArgumentList "`"$vbsPath`""
        if ($script:NotifyIcon) { $script:NotifyIcon.Visible = $false; $script:NotifyIcon.Dispose() }
        $fxWindow.Close(); $subtitleWindow.Close(); $window.Close()
        [System.Windows.Application]::Current.Shutdown()
    } catch {
        Get-ChildItem $PSScriptRoot -Filter '*.update_tmp' -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
        [System.Windows.Forms.MessageBox]::Show("Update failed safely (your current version was kept):`r`n$($_.Exception.Message)", 'Spotify Mini Player Update', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
    }
}

function Poll-PendingUpdateCheck {
    if ($null -eq $script:PendingUpdateTask -or -not $script:PendingUpdateTask.IsCompleted) { return }
    $task = $script:PendingUpdateTask; $isManual = $script:PendingUpdateManual
    $script:PendingUpdateTask = $null; $script:PendingUpdateManual = $false
    if ($task.IsFaulted -or $task.IsCanceled) {
        if ($isManual) {
            [System.Windows.Forms.MessageBox]::Show("Could not reach GitHub to check for updates.", 'Spotify Mini Player', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
        }
        return
    }
    try {
        $resp = $task.Result
        if (-not $resp.IsSuccessStatusCode) {
            if ($isManual) { [System.Windows.Forms.MessageBox]::Show("You're on v$($script:AppVersion) (no newer release found).", 'Spotify Mini Player', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null }
            return
        }
        $json = ($resp.Content.ReadAsStringAsync().Result) | ConvertFrom-Json
        $tag  = [string](Get-JsonProp $json 'tag_name')
        $verStr = ($tag -replace '^[vV]', '').Trim()
        if ([string]::IsNullOrWhiteSpace($verStr)) { return }
        $remoteVer = [Version]$verStr
        $localVer  = [Version]$script:AppVersion
        if ($remoteVer -gt $localVer) {
            $notes = [string](Get-JsonProp $json 'body')
            if ($notes.Length -gt 380) { $notes = $notes.Substring(0, 380).Trim() + '...' }
            $prompt = "A new version of Spotify Mini Player ($tag) is available!`r`nYou currently have v$($script:AppVersion).`r`n"
            if (-not [string]::IsNullOrWhiteSpace($notes)) { $prompt += "`r`nWhat's new:`r`n$notes`r`n" }
            $prompt += "`r`nDownload and install the update now?`r`n(Your settings and Spotify login will be preserved.)"
            $ans = [System.Windows.Forms.MessageBox]::Show($prompt, "Update Available ($tag)", [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Information)
            if ($ans -eq [System.Windows.Forms.DialogResult]::Yes) {
                Install-LiveUpdate $tag
            }
        } elseif ($isManual) {
            [System.Windows.Forms.MessageBox]::Show("You're already on the latest version (v$($script:AppVersion))!", 'Spotify Mini Player', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
        }
    } catch {}
}

$script:StartupUpdateTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:StartupUpdateTimer.Interval = [TimeSpan]::FromSeconds(4)
$script:StartupUpdateTimer.Add_Tick({
    $script:StartupUpdateTimer.Stop()
    Start-UpdateCheck
})
$script:StartupUpdateTimer.Start()

$script:NotifyIcon.Add_MouseClick({
    param($s, $e)
    if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) {
        if ($script:IsCardShown -and -not $script:Settings.IsPinned -and -not $script:IsCustomizing) { Hide-Widget }
        else { $state = Get-SpotifyState; Update-WidgetUI $state; Show-Widget }
    }
})

# Non-blocking Async Polling Loop (zero UI lag in games)
$script:PropsAsTask = $script:AsTaskGeneric.MakeGenericMethod([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties])
$script:PendingPropsTask = $null; $script:PendingSession = $null; $script:TicksSinceLastPoll = 0

$pollTimer = New-Object System.Windows.Threading.DispatcherTimer
$pollTimer.Interval = [TimeSpan]::FromMilliseconds(250)
$pollTimer.Add_Tick({
    if ($null -ne $script:PendingPropsTask) {
        if (-not $script:PendingPropsTask.IsCompleted) { return }
        $task = $script:PendingPropsTask; $session = $script:PendingSession
        $script:PendingPropsTask = $null; $script:PendingSession = $null
        if ($task.IsFaulted -or $task.IsCanceled) { return }
        try {
            $props = $task.Result; $info = $session.GetPlaybackInfo()
            $status = if ($info) { $info.PlaybackStatus.ToString() } else { 'Closed' }
            $title = if ($props.Title) { $props.Title.Trim() } else { '' }
            $artist = if ($props.Artist) { $props.Artist.Trim() } else { '' }
            $album = if ($props.AlbumTitle) { $props.AlbumTitle.Trim() } else { '' }
            $state = [pscustomobject]@{
                Connected = ($title -ne ''); Title = if ($title) { $title } else { 'Nothing playing' }
                Artist = if ($artist) { $artist } else { 'Spotify' }; Album = $album; IsPlaying = ($status -eq 'Playing')
                Thumbnail = $props.Thumbnail; TrackKey = "$title::$artist"
            }
            $isNewTrack = ($state.Connected -and $state.TrackKey -ne $script:LastTrackKey)
            $justStarted = ($state.Connected -and -not $script:WasPlaying -and $state.IsPlaying -and $script:LastTrackKey -eq '')
            Update-WidgetUI $state -AnimateChange:$isNewTrack
            if ($state.Connected -and $state.IsPlaying -and ($isNewTrack -or $justStarted)) {
                $script:LastTrackKey = $state.TrackKey
                $script:ApiClockAnchoredUtc = [DateTimeOffset]::MinValue
                # Sync TrackDuration FIRST before Request-LyricsForTrack so LRCLIB gets the exact new song duration!
                Sync-SpotifyTimeline $session -Force
                Sync-SpotifyVolume
                if (Get-Command Start-AsyncSpotifyPlayerSync -ErrorAction SilentlyContinue) { Start-AsyncSpotifyPlayerSync }
                $script:DelayedApiSyncTimer.Stop()
                $script:DelayedApiSyncTimer.Start()
                Request-LyricsForTrack $state.Title $state.Artist $state.TrackKey $state.Album
                if ($script:Settings.AutoPopupEnabled) { Show-Widget }
            }
            $script:WasPlaying = $state.IsPlaying
            if ($script:IsCardShown -or $script:Settings.SubtitleMode) { Sync-SpotifyTimeline $session }
            Update-SubtitleWindowVisibility
        } catch {}
        return
    }

    try {
        Poll-PendingUpdateCheck
        Poll-PendingLyrics
        if ((Get-Command Poll-AsyncSpotifyApi -ErrorAction SilentlyContinue) -and (Poll-AsyncSpotifyApi)) {
            Update-SpotifyExtraControlsUI
            if (-not $script:IsDraggingVolume -and $script:LastSyncedApiVol -ge 0) {
                Set-VolumeBarVisual ($script:LastSyncedApiVol / 100.0) ($script:LastSyncedApiVol -eq 0)
            }
            # Dual-Clock Anchor: lock directly to Spotify Web API's exact RTT-compensated progress_ms (never overwritten by stale SMTC!)
            if ($script:ApiProgressMs -ge 0 -and $null -ne $script:ApiProgressSw -and $script:WasPlaying) {
                $apiSec = ($script:ApiProgressMs + $script:ApiProgressSw.ElapsedMilliseconds) / 1000.0
                $smtcSec = Get-RawSongSecond
                if ([Math]::Abs($apiSec - $smtcSec) -gt 0.12 -and [Math]::Abs($apiSec - $smtcSec) -lt 15.0) {
                    $script:TrackBasePosition   = [TimeSpan]::FromSeconds($apiSec)
                    $script:TrackBaseTimeUtc    = [DateTimeOffset]::UtcNow
                    $script:ApiClockAnchoredUtc = [DateTimeOffset]::UtcNow
                }
            }
        }
        if (($script:IsCardShown -or $script:Settings.SubtitleMode) -and $script:WasPlaying) { Render-ProgressFromTimeline }

        # Fast 250ms cursor-visibility & Smart Game HUD check (zero-cost Win32 call so camera look immediately ignores island)
        if ($script:IsCardShown -or $subtitleWindow.IsVisible) { Update-EffectiveClickThrough }
    } catch {}

    $script:TicksSinceLastPoll++
    if ($script:TicksSinceLastPoll -lt 4) { return }
    $script:TicksSinceLastPoll = 0

    $session = Get-SpotifySession
    if ($null -eq $session) {
        if ($script:WasPlaying) {
            $script:WasPlaying = $false
            Update-WidgetUI ([pscustomobject]@{ Connected = $false; Title = 'Spotify not playing'; Artist = 'Open Spotify on your PC'; IsPlaying = $false; Thumbnail = $null; TrackKey = '' })
        }
        return
    }
    try {
        $script:PendingSession = $session
        $script:PendingPropsTask = $script:PropsAsTask.Invoke($null, @($session.TryGetMediaPropertiesAsync()))
    } catch { $script:PendingSession = $null; $script:PendingPropsTask = $null }
})

$script:TooltipTitleBlocks = New-Object System.Collections.Generic.List[object]

function Register-OptionHint($Element, [string]$HintText) {
    if ($null -eq $Element) { return }
    $parts = $HintText -split ':\s*', 2
    $cardTitle = if ($parts.Count -eq 2) { $parts[0] } else { 'Option' }
    $cardBody  = if ($parts.Count -eq 2) { $parts[1] } else { $HintText }

    $stack = New-Object System.Windows.Controls.StackPanel
    $titleTb = New-Object System.Windows.Controls.TextBlock
    $titleTb.Text = $cardTitle
    $titleTb.FontSize = 11.5
    $titleTb.FontWeight = [System.Windows.FontWeights]::Bold
    $titleTb.Foreground = New-HexBrush $script:ActiveAccentHex
    $titleTb.Margin = [System.Windows.Thickness]::new(0, 0, 0, 3)

    $bodyTb = New-Object System.Windows.Controls.TextBlock
    $bodyTb.Text = $cardBody
    $bodyTb.FontSize = 11
    $bodyTb.Foreground = New-HexBrush '#E4E4EE'
    $bodyTb.TextWrapping = [System.Windows.TextWrapping]::Wrap
    $bodyTb.LineHeight = 15

    $null = $stack.Children.Add($titleTb)
    $null = $stack.Children.Add($bodyTb)
    $script:TooltipTitleBlocks.Add($titleTb)

    $tt = New-Object System.Windows.Controls.ToolTip
    $tt.Content = $stack
    $tt.Placement = [System.Windows.Controls.Primitives.PlacementMode]::Mouse
    $tt.VerticalOffset = 14
    $tt.Add_Opened({
        param($sender, $e)
        try {
            $src = [System.Windows.PresentationSource]::FromVisual($sender)
            if ($null -ne $src -and $src.Handle -ne [IntPtr]::Zero) {
                [Win32Overlay]::SetWindowPos($src.Handle, [Win32Overlay]::HWND_TOPMOST, 0, 0, 0, 0,
                    ([Win32Overlay]::SWP_NOMOVE -bor [Win32Overlay]::SWP_NOSIZE -bor [Win32Overlay]::SWP_NOACTIVATE)) | Out-Null
            }
        } catch {}
    })
    $Element.ToolTip = $tt
    [System.Windows.Controls.ToolTipService]::SetInitialShowDelay($Element, 120)
    [System.Windows.Controls.ToolTipService]::SetBetweenShowDelay($Element, 80)
    [System.Windows.Controls.ToolTipService]::SetShowDuration($Element, 15000)
}

Register-OptionHint $tabLookBtn 'Style Tab: Card style, background tint, overall opacity, accent color, and lyrics color.'
Register-OptionHint $tabLyricsBtn 'Lyrics & FX Tab: 2-Line Lyrics, Movie Subtitles, subtitle bar size, Word FX, FX intensity, and Bass Beat Bounce.'
Register-OptionHint $tabLayoutBtn 'Layout Tab: Widget size, screen corner snap, entrance animations, auto-hide timer, and Dynamic Island.'
Register-OptionHint $tabFeaturesBtn 'Gaming Tab: Gaming Mode, Mouse Click-Through (Off / Auto / Always), and Spotify account connection.'
Register-OptionHint $spotifyApiPill 'Connect Spotify: One-time login to control Spotify''s real in-app volume slider, Liked Songs heart, Shuffle, and Repeat.'
Register-OptionHint $accentPickerBtn 'Accent Color Picker: Choose any custom RGB color for the buttons, glowing border, bars, and beat visualizer.'
Register-OptionHint $accentHexBox 'Accent Hex Code: Type any #RRGGBB color (e.g. #FF2A85) and press Enter.'
Register-OptionHint $textPickerBtn 'Lyrics Color Picker: Choose any custom RGB color for your lyrics without changing the song title.'
Register-OptionHint $textHexBox 'Lyrics Hex Code: Type any #RRGGBB color for your lyrics and press Enter.'
Register-OptionHint $tintHitArea 'BG Tint (0%-100%): Fades only the card background/blur while keeping text, artwork, and controls 100% crisp.'
Register-OptionHint $opacityHitArea 'Opacity (15%-100%): Adjusts overall transparency of the entire widget and Movie Subtitles window.'
Register-OptionHint $hideDelayHitArea 'Hide Delay (1s-60s): How long the popup stays visible before auto-hiding or collapsing into Dynamic Island.'
Register-OptionHint $hideDelayBox 'Hide Delay Seconds: Type any custom duration (1 to 300 seconds) and press Enter.'
Register-OptionHint $lyricsToggleRow '2-Line Lyrics: Turns live time-synced lyrics on or off (automatically fetched from LRCLIB).'
Register-OptionHint $subtitleModeRow 'Movie Subtitles: Moves lyrics into a separate draggable cinema subtitle bar at the bottom of your screen.'
Register-OptionHint $dynamicIslandRow 'Dynamic Island: Shrinks into a sleek pill after hiding instead of disappearing; blooms open on hover.'
Register-OptionHint $clickOffBtn 'Click-Through Off: Widget is always clickable normally, even while playing games.'
Register-OptionHint $clickAutoBtn 'Click-Through Auto (Games): Passes mouse clicks through during fullscreen gameplay, and stays clickable in menus and desktop.'
Register-OptionHint $clickAlwaysBtn 'Click-Through Always: Mouse clicks always pass straight through the widget (turn off anytime from the System Tray).'
Register-OptionHint $lyricWordFxBtn 'Word FX: Highlights every word as it''s sung and triggers custom colors & kinetic motion on power words (fire, lightning, love, ice, stars, dark, hype).'
Register-OptionHint $lyricSpotBtn 'Spotlight: Clean Apple-Music-style word-by-word highlight and gentle bounce using your chosen lyrics color.'
Register-OptionHint $lyricClassicBtn 'Classic Lyrics: Simple, distraction-free 2-line lyrics with a smooth fade between lines.'
Register-OptionHint $screenFxRow 'Screen Edge FX: Fires 100% click-through particle bursts around your lyrics whenever power words are sung!'
Register-OptionHint $drumFxRow 'Drum Hit Shockwave: Detects punchy Spotify kick/bass-drop spikes and bounces an elastic sonic wave + sparks inside your subtitle box!'
Register-OptionHint $contextMoodRow 'Context-Aware Mood FX: Scans each song''s lyrics to detect its vibe (Hype, Heartbreak, Romantic, Dark, Cosmic, Party, Chill) and adapts colors, word meanings, speed, and bass energy automatically.'
Register-OptionHint $bassScaleHitArea 'Bass FX Scale (0%-100%): Dial how strong or subtle the bass beat bounce, inner glow wave, and sparks are (release slider to preview).'
Register-OptionHint $fxIntLowBtn 'Low Intensity: Subtle, calm word pops and fewer, softer particles (ideal for competitive gaming).'
Register-OptionHint $fxIntMedBtn 'Medium Intensity: Balanced particle bursts and smooth kinetic word pops (default).'
Register-OptionHint $fxIntHighBtn 'High Intensity: Bigger, more frequent bursts and punchier word animations.'
Register-OptionHint $fxIntMaxBtn 'Max Intensity: Full concert overdrive — maximum particles, bigger glow, faster triggers.'
Register-OptionHint $subSizeSmallBtn 'Small Subtitles (560px, 16pt): Compact minimal subtitle bar ideal for gaming.'
Register-OptionHint $subSizeMedBtn 'Medium Subtitles (780px, 22pt): Balanced default movie subtitle size.'
Register-OptionHint $subSizeLargeBtn 'Large Subtitles (960px, 28pt): Big, bold lyrics easy to read across the room.'
Register-OptionHint $subSizeCinemaBtn 'Cinema Subtitles (1180px, 34pt): Ultrawide theater-scale lyric display.'
Register-OptionHint $gameModeCard 'Gaming Mode: Low-GPU performance profile with BelowNormal priority and zero focus steal while gaming.'
Register-OptionHint $smoothInGameCard 'Keep Smooth FX In-Game: Keeps full 60 FPS lyrics, Word FX, Bass Bounce, and beat bars active even while a fullscreen game is focused.'
Register-OptionHint $prioEcoBtn 'Eco Priority (BelowNormal): Lowest CPU priority so your game always gets first dibs on CPU resources.'
Register-OptionHint $prioNormalBtn 'Normal Priority: Balanced Windows priority for smooth 60 FPS animations on desktop and in games.'
Register-OptionHint $prioHighBtn 'High Priority (Boost): Allocates increased Windows CPU scheduling priority to the widget so lyrics and FX stay silky-smooth even during heavy 100%-load games.'

$themeHints = @{
    AlbumBlur   = 'Album Blur: Softly blurred album cover as the card background.'
    Glass       = 'Glass: Translucent smoked-glass card style.'
    Dark        = 'Dark: Classic Spotify dark gradient card.'
    Transparent = 'Transparent: Floating HUD style with crisp button halos and bordered bars.'
    PitchBlack  = 'Pitch Black: Pure AMOLED black card.'
}
foreach ($k in $script:ThemePillButtons.Keys) { Register-OptionHint $script:ThemePillButtons[$k] $themeHints[$k] }

Register-OptionHint $browseFontBtn 'All PC Fonts: Opens the Windows Font Picker so you can choose ANY font installed on your PC (including custom downloaded fonts!).'
foreach ($k in $script:FontPillButtons.Keys) {
    Register-OptionHint $script:FontPillButtons[$k] "Font ($k): Applies $k live to the widget and Movie Subtitles bar."
}

$sizeHints = @{
    Compact = 'Compact (368px): Minimal footprint ideal for gaming.'
    Medium  = 'Medium (434px): Balanced default size.'
    Wide    = 'Wide (508px): Spacious banner layout with larger art and text.'
}
foreach ($k in $script:SizePillButtons.Keys) { Register-OptionHint $script:SizePillButtons[$k] $sizeHints[$k] }

$animHints = @{
    DropDown   = 'Drop Down: Drops smoothly down from the top edge of your screen.'
    SlideUp    = 'Slide Up: Glides smoothly up from the bottom.'
    SlideRight = 'Slide Right: Slides in cleanly from the right edge.'
    PopBounce  = 'Pop & Bounce: Springs open with a soft bounce.'
    SmoothFade = 'Smooth Fade: Minimal gentle fade-in.'
    ZoomPop    = 'Zoom Pop: Crisp zoom-in entrance.'
}
foreach ($k in $script:AnimPillButtons.Keys) { Register-OptionHint $script:AnimPillButtons[$k] $animHints[$k] }

foreach ($k in $script:CornerPillButtons.Keys) {
    Register-OptionHint $script:CornerPillButtons[$k] "Screen Corner ($k): Snaps the widget here (or drag anywhere on screen for a custom spot)."
}

# Start WPF application
$app = New-Object System.Windows.Application
$app.ShutdownMode = [System.Windows.ShutdownMode]::OnExplicitShutdown

# Global crash shield + diagnostic logger (prevents transient UI/dialog/WinRT errors from silently killing the widget)
$script:CrashLogPath = Join-Path $PSScriptRoot 'crash.log'
$app.Add_DispatcherUnhandledException({
    param($sender, $e)
    try {
        $ex = $e.Exception
        $msg = "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] DispatcherUnhandledException: $($ex.GetType().FullName): $($ex.Message)`r`n$($ex.StackTrace)"
        if ($ex.InnerException) {
            $msg += "`r`nInner: $($ex.InnerException.GetType().FullName): $($ex.InnerException.Message)"
        }
        Add-Content -Path $script:CrashLogPath -Value "$msg`r`n---" -ErrorAction SilentlyContinue
    } catch {}
    $e.Handled = $true
})
[AppDomain]::CurrentDomain.Add_UnhandledException({
    param($sender, $e)
    try {
        $ex = $e.ExceptionObject
        Add-Content -Path $script:CrashLogPath -Value "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] AppDomainUnhandledException: $ex`r`n---" -ErrorAction SilentlyContinue
    } catch {}
})

Apply-ProcessPriority
Update-BeatTimerCadence
Apply-CardTheme $script:Settings.CardTheme
Apply-WidgetSize $script:Settings.WidgetSize
Apply-SubtitleSize $script:Settings.SubtitleSize
Apply-WidgetFont $script:Settings.FontFamily
Apply-AccentColor $script:Settings.AccentColor
Apply-TextColor $script:Settings.TextColor
Apply-CardOpacity $script:Settings.CardOpacity
Update-BassScaleVisual
Apply-HideDelay $script:Settings.AutoHideSeconds
Apply-LyricVisualMode $script:Settings.LyricVisualMode
Update-PinVisuals
Set-AnimationStyle $script:Settings.AnimationStyle
Sync-SpotifyVolume

$initialState = Get-SpotifyState
Update-WidgetUI $initialState
if ($initialState.Connected) {
    $script:LastTrackKey = $initialState.TrackKey
    $script:WasPlaying = $initialState.IsPlaying
    Sync-SpotifyTimeline (Get-SpotifySession) -Force
    if (Get-Command Start-AsyncSpotifyPlayerSync -ErrorAction SilentlyContinue) { Start-AsyncSpotifyPlayerSync }
    Request-LyricsForTrack $initialState.Title $initialState.Artist $initialState.TrackKey $initialState.Album
}
Show-Widget -DurationMs 9000
$pollTimer.Start()

try {
    $null = $app.Run()
} finally {
    $pollTimer.Stop(); $script:HideTimer.Stop(); Stop-Equalizer
    if ($script:NotifyIcon) { $script:NotifyIcon.Visible = $false; $script:NotifyIcon.Dispose() }
}
