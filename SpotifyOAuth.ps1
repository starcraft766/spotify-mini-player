#requires -Version 5.1
<#
  SpotifyOAuth.ps1 - One-time Spotify PKCE OAuth & In-App Volume API helper
  Uses Authorization Code with PKCE (no client secret required) + loopback http://127.0.0.1:8888/callback
#>

$script:SpotifyAuthPath    = Join-Path $PSScriptRoot 'spotify_auth.json'
$script:SpotifyRedirectUri = 'http://127.0.0.1:8888/callback'
$script:SpotifyScopes      = 'user-read-playback-state user-modify-playback-state user-library-read user-library-modify'
$script:SpotifyAuth        = $null
$script:LastNonZeroApiVol  = 50
$script:CurrentTrackId     = ''
$script:CurrentTrackLiked  = $false
$script:CurrentShuffle     = $false
$script:CurrentRepeat      = 'off'
$script:NeedsLibraryReauth = $false

# Shared non-blocking HttpClient for zero-stutter Spotify API calls
$script:ApiHttp = New-Object System.Net.Http.HttpClient
$script:ApiHttp.Timeout = [TimeSpan]::FromSeconds(4)

$script:PendingPlayerTask   = $null
$script:PendingPlayerSentSw = $null
$script:ApiProgressMs       = -1L
$script:ApiProgressSw       = $null
$script:PendingSavedTask    = $null
$script:PendingSavedId      = ''

function Start-AsyncSpotifyPlayerSync {
    if ($null -ne $script:PendingPlayerTask) { return }
    $token = Get-SpotifyValidToken
    if (-not $token) { return }
    try {
        $req = New-Object System.Net.Http.HttpRequestMessage([System.Net.Http.HttpMethod]::Get, 'https://api.spotify.com/v1/me/player')
        $req.Headers.Authorization = New-Object System.Net.Http.Headers.AuthenticationHeaderValue('Bearer', $token)
        $script:PendingPlayerSentSw = [System.Diagnostics.Stopwatch]::StartNew()
        $script:PendingPlayerTask = $script:ApiHttp.SendAsync($req)
    } catch { $script:PendingPlayerTask = $null }
}

function Start-AsyncSpotifySavedCheck([string]$TrackId) {
    if ([string]::IsNullOrWhiteSpace($TrackId) -or $null -ne $script:PendingSavedTask) { return }
    $token = Get-SpotifyValidToken
    if (-not $token) { return }
    try {
        $uriParam = [Uri]::EscapeDataString("spotify:track:$TrackId")
        $req = New-Object System.Net.Http.HttpRequestMessage([System.Net.Http.HttpMethod]::Get, "https://api.spotify.com/v1/me/library/contains?uris=$uriParam")
        $req.Headers.Authorization = New-Object System.Net.Http.Headers.AuthenticationHeaderValue('Bearer', $token)
        $script:PendingSavedId   = $TrackId
        $script:PendingSavedTask = $script:ApiHttp.SendAsync($req)
    } catch { $script:PendingSavedTask = $null }
}

function Send-AsyncSpotifyPut([string]$Url) {
    $token = Get-SpotifyValidToken
    if (-not $token) { return }
    try {
        $req = New-Object System.Net.Http.HttpRequestMessage([System.Net.Http.HttpMethod]::Put, $Url)
        $req.Headers.Authorization = New-Object System.Net.Http.Headers.AuthenticationHeaderValue('Bearer', $token)
        $null = $script:ApiHttp.SendAsync($req)
    } catch {}
}

function Send-AsyncSpotifyTrackSaved([string]$TrackId, [bool]$Save) {
    if ([string]::IsNullOrWhiteSpace($TrackId)) { return }
    $token = Get-SpotifyValidToken
    if (-not $token) { return }
    try {
        $uriParam = [Uri]::EscapeDataString("spotify:track:$TrackId")
        $method = if ($Save) { [System.Net.Http.HttpMethod]::Put } else { [System.Net.Http.HttpMethod]::Delete }
        $req = New-Object System.Net.Http.HttpRequestMessage($method, "https://api.spotify.com/v1/me/library?uris=$uriParam")
        $req.Headers.Authorization = New-Object System.Net.Http.Headers.AuthenticationHeaderValue('Bearer', $token)
        $null = $script:ApiHttp.SendAsync($req)
        $script:CurrentTrackLiked = $Save
    } catch {}
}

function Poll-AsyncSpotifyApi {
    $updated = $false

    if ($null -ne $script:PendingPlayerTask -and $script:PendingPlayerTask.IsCompleted) {
        $t = $script:PendingPlayerTask
        $script:PendingPlayerTask = $null
        if (-not $t.IsFaulted -and -not $t.IsCanceled) {
            try {
                $respMsg = $t.Result
                if ($respMsg.IsSuccessStatusCode) {
                    $body = $respMsg.Content.ReadAsStringAsync().Result
                    if (-not [string]::IsNullOrWhiteSpace($body)) {
                        $resp = $body | ConvertFrom-Json
                        $dev = Get-JsonProp $resp 'device'
                        if ($null -ne $dev) {
                            $vp = Get-JsonProp $dev 'volume_percent'
                            if ($null -ne $vp) {
                                $v = [int]$vp
                                if ($v -gt 0) { $script:LastNonZeroApiVol = $v }
                                $script:LastSyncedApiVol = $v
                            }
                        }
                        $item = Get-JsonProp $resp 'item'
                        if ($null -ne $item) {
                            $tid = Get-JsonProp $item 'id'
                            if ($tid) {
                                $script:CurrentTrackId = [string]$tid
                                Start-AsyncSpotifySavedCheck $script:CurrentTrackId
                            }
                        }
                        $shuf = Get-JsonProp $resp 'shuffle_state'
                        if ($null -ne $shuf) { $script:CurrentShuffle = [bool]$shuf }
                        $rep = Get-JsonProp $resp 'repeat_state'
                        if ($rep) { $script:CurrentRepeat = [string]$rep }
                        $pms = Get-JsonProp $resp 'progress_ms'
                        $isP = Get-JsonProp $resp 'is_playing'
                        if ($null -ne $pms -and $isP -eq $true) {
                            $rttHalf = if ($null -ne $script:PendingPlayerSentSw) { [long]($script:PendingPlayerSentSw.ElapsedMilliseconds / 2) } else { 0L }
                            $script:ApiProgressMs = [long]$pms + $rttHalf
                            $script:ApiProgressSw = [System.Diagnostics.Stopwatch]::StartNew()
                        }
                        $updated = $true
                    }
                }
            } catch {}
        }
    }

    if ($null -ne $script:PendingSavedTask -and $script:PendingSavedTask.IsCompleted) {
        $t = $script:PendingSavedTask
        $script:PendingSavedTask = $null
        if (-not $t.IsFaulted -and -not $t.IsCanceled) {
            try {
                $respMsg = $t.Result
                if ([int]$respMsg.StatusCode -eq 403) {
                    $script:NeedsLibraryReauth = $true
                } elseif ($respMsg.IsSuccessStatusCode) {
                    $script:NeedsLibraryReauth = $false
                    $body = $respMsg.Content.ReadAsStringAsync().Result
                    $arr = $body | ConvertFrom-Json
                    if ($null -ne $arr -and @($arr).Count -gt 0) {
                        $script:CurrentTrackLiked = [bool](@($arr)[0])
                        $updated = $true
                    }
                }
            } catch {}
        }
    }

    return $updated
}

function Load-SpotifyAuth {
    if (-not (Test-Path $script:SpotifyAuthPath)) {
        $script:SpotifyAuth = $null
        return
    }
    try {
        $raw = Get-Content $script:SpotifyAuthPath -Raw | ConvertFrom-Json
        $script:SpotifyAuth = [pscustomobject]@{
            ClientId     = [string](Get-JsonProp $raw 'ClientId')
            AccessToken  = [string](Get-JsonProp $raw 'AccessToken')
            RefreshToken = [string](Get-JsonProp $raw 'RefreshToken')
            ExpiresAtUtc = [string](Get-JsonProp $raw 'ExpiresAtUtc')
        }
    } catch {
        $script:SpotifyAuth = $null
    }
}

function Save-SpotifyAuth {
    if ($null -eq $script:SpotifyAuth) { return }
    try {
        $json = $script:SpotifyAuth | ConvertTo-Json -Depth 3
        [System.IO.File]::WriteAllText($script:SpotifyAuthPath, $json, [System.Text.Encoding]::UTF8)
    } catch {}
}

function Disconnect-SpotifyAuth {
    $script:SpotifyAuth = $null
    if (Test-Path $script:SpotifyAuthPath) {
        Remove-Item $script:SpotifyAuthPath -Force -ErrorAction SilentlyContinue
    }
}

function Test-SpotifyApiConnected {
    return ($null -ne $script:SpotifyAuth -and -not [string]::IsNullOrWhiteSpace($script:SpotifyAuth.RefreshToken))
}

function ConvertTo-Base64Url([byte[]]$Bytes) {
    return [Convert]::ToBase64String($Bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
}

function New-PkcePair {
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    $bytes = New-Object byte[] 48
    $rng.GetBytes($bytes)
    $rng.Dispose()
    $verifier = ConvertTo-Base64Url $bytes

    $sha = [System.Security.Cryptography.SHA256]::Create()
    $hash = $sha.ComputeHash([System.Text.Encoding]::ASCII.GetBytes($verifier))
    $sha.Dispose()
    $challenge = ConvertTo-Base64Url $hash

    return [pscustomobject]@{ Verifier = $verifier; Challenge = $challenge }
}

function Refresh-SpotifyAccessToken {
    if (-not (Test-SpotifyApiConnected)) { return $false }
    try {
        $body = @{
            client_id     = $script:SpotifyAuth.ClientId
            grant_type    = 'refresh_token'
            refresh_token = $script:SpotifyAuth.RefreshToken
        }
        $resp = Invoke-RestMethod -Method Post -Uri 'https://accounts.spotify.com/api/token' -ContentType 'application/x-www-form-urlencoded' -Body $body -TimeoutSec 6
        if ($resp.access_token) {
            $script:SpotifyAuth.AccessToken = [string]$resp.access_token
            $newRefresh = Get-JsonProp $resp 'refresh_token'
            if ($newRefresh) { $script:SpotifyAuth.RefreshToken = [string]$newRefresh }
            $expiresIn = if ($resp.expires_in) { [int]$resp.expires_in } else { 3600 }
            $script:SpotifyAuth.ExpiresAtUtc = ([DateTimeOffset]::UtcNow.AddSeconds($expiresIn - 120)).ToString('o')
            Save-SpotifyAuth
            return $true
        }
    } catch {}
    return $false
}

function Get-SpotifyValidToken {
    if (-not (Test-SpotifyApiConnected)) { return $null }
    $needsRefresh = [string]::IsNullOrWhiteSpace($script:SpotifyAuth.AccessToken)
    if (-not $needsRefresh -and $script:SpotifyAuth.ExpiresAtUtc) {
        try {
            $exp = [DateTimeOffset]::Parse($script:SpotifyAuth.ExpiresAtUtc)
            if ([DateTimeOffset]::UtcNow -ge $exp) { $needsRefresh = $true }
        } catch { $needsRefresh = $true }
    }
    if ($needsRefresh) {
        if (-not (Refresh-SpotifyAccessToken)) { return $null }
    }
    return $script:SpotifyAuth.AccessToken
}

function Get-SpotifyApiVolume {
    $details = Get-SpotifyPlaybackDetails
    if ($null -ne $details -and $details.VolumePercent -ge 0) {
        return $details.VolumePercent
    }
    return -1
}

function Get-SpotifyPlaybackDetails {
    $token = Get-SpotifyValidToken
    if (-not $token) { return $null }
    try {
        $headers = @{ Authorization = "Bearer $token" }
        $resp = Invoke-RestMethod -Method Get -Uri 'https://api.spotify.com/v1/me/player' -Headers $headers -TimeoutSec 4
        if ($null -eq $resp) { return $null }

        $vol = -1
        $dev = Get-JsonProp $resp 'device'
        if ($null -ne $dev) {
            $vp = Get-JsonProp $dev 'volume_percent'
            if ($null -ne $vp) {
                $vol = [int]$vp
                if ($vol -gt 0) { $script:LastNonZeroApiVol = $vol }
            }
        }

        $trackId = ''
        $item = Get-JsonProp $resp 'item'
        if ($null -ne $item) {
            $tid = Get-JsonProp $item 'id'
            if ($tid) { $trackId = [string]$tid }
        }
        $script:CurrentTrackId = $trackId

        $shuf = Get-JsonProp $resp 'shuffle_state'
        if ($null -ne $shuf) { $script:CurrentShuffle = [bool]$shuf }

        $rep = Get-JsonProp $resp 'repeat_state'
        if ($rep) { $script:CurrentRepeat = [string]$rep }

        return [pscustomobject]@{
            TrackId       = $trackId
            VolumePercent = $vol
            ShuffleState  = $script:CurrentShuffle
            RepeatState   = $script:CurrentRepeat
        }
    } catch {}
    return $null
}

function Test-SpotifyTrackSaved([string]$TrackId) {
    if ([string]::IsNullOrWhiteSpace($TrackId)) { return $false }
    $token = Get-SpotifyValidToken
    if (-not $token) { return $false }
    try {
        $headers = @{ Authorization = "Bearer $token" }
        $uriParam = [Uri]::EscapeDataString("spotify:track:$TrackId")
        $resp = Invoke-RestMethod -Method Get -Uri "https://api.spotify.com/v1/me/library/contains?uris=$uriParam" -Headers $headers -TimeoutSec 4
        $script:NeedsLibraryReauth = $false
        if ($null -ne $resp -and @($resp).Count -gt 0) {
            $script:CurrentTrackLiked = [bool](@($resp)[0])
            return $script:CurrentTrackLiked
        }
    } catch {
        if ($_.Exception.Message -match '403') { $script:NeedsLibraryReauth = $true }
    }
    return $false
}

function Set-SpotifyTrackSaved([string]$TrackId, [bool]$Save) {
    if ([string]::IsNullOrWhiteSpace($TrackId)) { return $false }
    $token = Get-SpotifyValidToken
    if (-not $token) { return $false }
    try {
        $headers = @{ Authorization = "Bearer $token" }
        $uriParam = [Uri]::EscapeDataString("spotify:track:$TrackId")
        $method = if ($Save) { 'Put' } else { 'Delete' }
        $null = Invoke-RestMethod -Method $method -Uri "https://api.spotify.com/v1/me/library?uris=$uriParam" -Headers $headers -TimeoutSec 4
        $script:NeedsLibraryReauth = $false
        $script:CurrentTrackLiked = $Save
        return $true
    } catch {
        if ($_.Exception.Message -match '403') { $script:NeedsLibraryReauth = $true }
        return $false
    }
}

function Set-SpotifyShuffle([bool]$State) {
    $token = Get-SpotifyValidToken
    if (-not $token) { return $false }
    try {
        $headers = @{ Authorization = "Bearer $token" }
        $flag = if ($State) { 'true' } else { 'false' }
        $null = Invoke-RestMethod -Method Put -Uri "https://api.spotify.com/v1/me/player/shuffle?state=$flag" -Headers $headers -TimeoutSec 4
        $script:CurrentShuffle = $State
        return $true
    } catch { return $false }
}

function Set-SpotifyRepeat([string]$Mode) {
    $token = Get-SpotifyValidToken
    if (-not $token) { return $false }
    try {
        $headers = @{ Authorization = "Bearer $token" }
        $null = Invoke-RestMethod -Method Put -Uri "https://api.spotify.com/v1/me/player/repeat?state=$Mode" -Headers $headers -TimeoutSec 4
        $script:CurrentRepeat = $Mode
        return $true
    } catch { return $false }
}

function Set-SpotifyApiVolume([int]$Percent) {
    $token = Get-SpotifyValidToken
    if (-not $token) { return $false }
    $clamped = [Math]::Min(100, [Math]::Max(0, $Percent))
    if ($clamped -gt 0) { $script:LastNonZeroApiVol = $clamped }
    try {
        $headers = @{ Authorization = "Bearer $token" }
        $null = Invoke-RestMethod -Method Put -Uri "https://api.spotify.com/v1/me/player/volume?volume_percent=$clamped" -Headers $headers -TimeoutSec 4
        return $true
    } catch {
        return $false
    }
}

function Show-SpotifyConnectDialog {
    $existingClientId = if ($script:SpotifyAuth -and $script:SpotifyAuth.ClientId) { $script:SpotifyAuth.ClientId } else { '' }

    [xml]$dlgXaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Connect Spotify In-App Volume"
        Width="440"
        SizeToContent="Height"
        WindowStartupLocation="CenterScreen"
        ResizeMode="NoResize"
        Background="#141418"
        Foreground="#FFFFFF"
        Topmost="True"
        FontFamily="Segoe UI">
    <StackPanel Margin="20">
        <TextBlock Text="One-Time Spotify Login" FontSize="17" FontWeight="Bold" Foreground="#1DB954" Margin="0,0,0,6"/>
        <TextBlock TextWrapping="Wrap" FontSize="12" Foreground="#C8C8D4" Margin="0,0,0,12"
                   Text="Connect your Spotify account once so the widget controls Spotify's real in-app green volume slider (requires Spotify Premium for API volume control)."/>

        <Border Background="#1E1F26" BorderBrush="#2CFFFFFF" BorderThickness="1" CornerRadius="10" Padding="12" Margin="0,0,0,12">
            <StackPanel>
                <TextBlock Text="1. Open Spotify Developer Dashboard and click 'Create app'" FontSize="11.5" FontWeight="SemiBold" Foreground="#FFFFFF" Margin="0,0,0,6"/>
                <Button x:Name="OpenDashBtn" Content="Open developer.spotify.com/dashboard" Background="#1DB954" Foreground="#0E0E10" FontWeight="Bold" Padding="10,6" BorderThickness="0" Cursor="Hand" HorizontalAlignment="Left" Margin="0,0,0,10"/>

                <TextBlock Text="2. Paste this exact Redirect URI into your app settings:" FontSize="11.5" FontWeight="SemiBold" Foreground="#FFFFFF" Margin="0,0,0,4"/>
                <Grid Margin="0,0,0,10">
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="Auto"/>
                    </Grid.ColumnDefinitions>
                    <TextBox x:Name="RedirectBox" Grid.Column="0" Text="http://127.0.0.1:8888/callback" IsReadOnly="True" Background="#101014" Foreground="#67E8F9" BorderBrush="#33FFFFFF" Padding="7,5" FontSize="11.5"/>
                    <Button x:Name="CopyRedirectBtn" Grid.Column="1" Content="Copy" Background="#2A2B36" Foreground="#FFFFFF" BorderThickness="0" Padding="10,5" Margin="6,0,0,0" Cursor="Hand"/>
                </Grid>

                <TextBlock Text="3. Check 'Web API', save, then paste your Client ID below:" FontSize="11.5" FontWeight="SemiBold" Foreground="#FFFFFF" Margin="0,0,0,4"/>
                <TextBox x:Name="ClientIdBox" Background="#101014" Foreground="#FFFFFF" CaretBrush="#FFFFFF" BorderBrush="#44FFFFFF" Padding="8,6" FontSize="12"/>
            </StackPanel>
        </Border>

        <TextBlock x:Name="StatusText" Text="" FontSize="11.5" Foreground="#FDE047" TextWrapping="Wrap" Margin="0,0,0,10"/>

        <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
            <Button x:Name="CancelBtn" Content="Cancel" Background="#2A2B36" Foreground="#D0D0DC" BorderThickness="0" Padding="14,7" Margin="0,0,8,0" Cursor="Hand"/>
            <Button x:Name="ConnectBtn" Content="Login with Spotify" Background="#1DB954" Foreground="#0E0E10" FontWeight="Bold" BorderThickness="0" Padding="16,7" Cursor="Hand"/>
        </StackPanel>
    </StackPanel>
</Window>
"@

    $dlg = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $dlgXaml))
    $openDashBtn     = $dlg.FindName('OpenDashBtn')
    $copyRedirectBtn = $dlg.FindName('CopyRedirectBtn')
    $clientIdBox     = $dlg.FindName('ClientIdBox')
    $statusText      = $dlg.FindName('StatusText')
    $cancelBtn       = $dlg.FindName('CancelBtn')
    $connectBtn      = $dlg.FindName('ConnectBtn')

    $clientIdBox.Text = $existingClientId
    $script:OAuthDialogSuccess = $false

    $openDashBtn.Add_Click({ Start-Process 'https://developer.spotify.com/dashboard' })
    $copyRedirectBtn.Add_Click({
        [System.Windows.Clipboard]::SetText($script:SpotifyRedirectUri)
        $copyRedirectBtn.Content = 'Copied!'
    })
    $cancelBtn.Add_Click({ $dlg.Close() })

    $connectBtn.Add_Click({
        $cid = $clientIdBox.Text.Trim()
        if ($cid.Length -lt 16) {
            $statusText.Text = 'Please paste your Spotify Client ID (32-character hex string) first.'
            return
        }

        $connectBtn.IsEnabled = $false
        $statusText.Text = 'Opening browser for Spotify login... approve access to continue.'
        [System.Windows.Forms.Application]::DoEvents()

        $pkce = New-PkcePair
        $state = [Guid]::NewGuid().ToString('N')
        $listener = New-Object System.Net.HttpListener
        $listener.Prefixes.Add('http://127.0.0.1:8888/callback/')

        try {
            $listener.Start()
            $authUrl = "https://accounts.spotify.com/authorize?response_type=code" +
                "&client_id=$([Uri]::EscapeDataString($cid))" +
                "&scope=$([Uri]::EscapeDataString($script:SpotifyScopes))" +
                "&redirect_uri=$([Uri]::EscapeDataString($script:SpotifyRedirectUri))" +
                "&state=$state" +
                "&code_challenge_method=S256" +
                "&code_challenge=$($pkce.Challenge)"
            Start-Process $authUrl

            $ctxTask = $listener.GetContextAsync()
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            while (-not $ctxTask.IsCompleted -and $sw.ElapsedMilliseconds -lt 120000) {
                [System.Windows.Forms.Application]::DoEvents()
                Start-Sleep -Milliseconds 40
            }

            if (-not $ctxTask.IsCompleted) {
                $statusText.Text = 'Login timed out. Click Login with Spotify to try again.'
                $connectBtn.IsEnabled = $true
                return
            }

            $ctx = $ctxTask.Result
            $qs = $ctx.Request.QueryString
            $code = $qs['code']
            $err  = $qs['error']

            $html = if ($code) {
                '<html><body style="background:#121216;color:#fff;font-family:Segoe UI,sans-serif;text-align:center;padding-top:80px;"><h2 style="color:#1DB954;">Spotify Connected!</h2><p>You can close this browser tab and return to your widget.</p></body></html>'
            } else {
                "<html><body style='background:#121216;color:#fff;font-family:Segoe UI,sans-serif;text-align:center;padding-top:80px;'><h2 style='color:#f87171;'>Login Cancelled</h2><p>$err</p></body></html>"
            }
            $buf = [System.Text.Encoding]::UTF8.GetBytes($html)
            $ctx.Response.ContentType = 'text/html; charset=utf-8'
            $ctx.Response.ContentLength64 = $buf.Length
            $ctx.Response.OutputStream.Write($buf, 0, $buf.Length)
            $ctx.Response.OutputStream.Close()

            if (-not $code) {
                $statusText.Text = "Spotify login was cancelled ($err)."
                $connectBtn.IsEnabled = $true
                return
            }

            $statusText.Text = 'Completing token exchange...'
            [System.Windows.Forms.Application]::DoEvents()

            $tokenBody = @{
                client_id     = $cid
                grant_type    = 'authorization_code'
                code          = $code
                redirect_uri  = $script:SpotifyRedirectUri
                code_verifier = $pkce.Verifier
            }
            $tokResp = Invoke-RestMethod -Method Post -Uri 'https://accounts.spotify.com/api/token' -ContentType 'application/x-www-form-urlencoded' -Body $tokenBody -TimeoutSec 8

            $expiresIn = if ($tokResp.expires_in) { [int]$tokResp.expires_in } else { 3600 }
            $script:SpotifyAuth = [pscustomobject]@{
                ClientId     = $cid
                AccessToken  = [string]$tokResp.access_token
                RefreshToken = [string]$tokResp.refresh_token
                ExpiresAtUtc = ([DateTimeOffset]::UtcNow.AddSeconds($expiresIn - 120)).ToString('o')
            }
            Save-SpotifyAuth
            $script:OAuthDialogSuccess = $true
            $dlg.Close()
        } catch {
            $statusText.Text = "Error: $($_.Exception.Message)"
            $connectBtn.IsEnabled = $true
        } finally {
            try { $listener.Stop(); $listener.Close() } catch {}
        }
    })

    $null = $dlg.ShowDialog()
    return $script:OAuthDialogSuccess
}

Load-SpotifyAuth
