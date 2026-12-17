# Spotify Mini Player — Native Windows Desktop Widget

![Spotify Mini Player Showcase](assets/preview.png)

A sleek, zero-lag, gaming-ready native Windows desktop overlay for the **Spotify Desktop app** (`Spotify.exe`). Built with PowerShell 5.1 + WPF + Win32/Core Audio — **no Electron, no browser required, no external installs**.

---

## Highlights

- **Apple-Music / Dynamic Island Inspired UI**
  - Blurred album-art glass backdrop with automatic dominant accent color extraction.
  - **Dynamic Island Mode**: Collapses into a sleek top micro-pill after hiding and blooms smoothly open on hover.
  - **5 Card Styles**: `Album Blur`, `Glass`, `Dark`, `Transparent` (floating HUD), and `Pitch Black` — plus universal **BG Tint** (`0%–100%`) and **Opacity** (`15%–100%`) sliders.
  - **18 Built-in Fonts + Full PC Font Browser**: Switch between *Modern, Gaming HUD, Cinema, Cyber Mono, Bold Poster, Handwritten* and more — or pick any font installed on your Windows PC.
- **1:1 Word-by-Word Synced Lyrics & Kinetic Word FX**
  - **True Millisecond Word-by-Word Sync (Auto-Uncensored)**: Fetches duration-matched **NetEase YRC** word-synced lyrics first (automatically merging uncensored words from **LRCLIB** while preserving exact millisecond word timestamps), with seamless **LRCLIB** fallback locked to Spotify's live clock.
  - **Context-Aware Mood FX**: Locally scans each song's lyrics in ~1 ms to detect its vibe (*Hype, Heartbreak, Romantic, Dark, Cosmic, Party, Chill*), dynamically adapting colors, animation speed, verse-vs-chorus energy, and word meanings (e.g., `"heart attack"` / `"broken heart"` splits cracked hearts instead of romantic hearts).
  - **Movie Subtitles Bar**: Separate draggable cinema lyrics window with **4 Size Presets** (`Small`, `Medium`, `Large`, `Cinema`).
  - **23 Context-Aware Power-Word & Phrase FX Categories** (*Fire, Electric, Love, Ice, Star, Dark, Money, Cosmic, Time, Wind, Toxic, Nature, Hype, Royal, Sound, Desire, Urgent, Heartache, Joy, Ocean, Blade, Smoke, Explicit* — 900+ root words & 2,500+ forms, including curling parallax **Ocean Waves**, diagonal **Blade Slashes**, billowing **Smoke Clouds**, 5-stage rotating **Explicit** combos, splitting **Broken Hearts**, and expanded **Toxic/Mix** glitch words).
  - **Combo Escalation**: Repeated triggers (e.g. *"boom, boom, boom"*) stack and scale up to 5× bigger!
  - **Elastic Bass Beat Bounce**: Real-time 60 FPS audio transient detector bounces a glowing sonic wave & sparks right inside the Movie Subtitles box (or along the bottom screen floor when subtitles are off), with its own `0%–100%` **Bass FX** scale slider.
- **Built-In Live Auto-Updater**
  - Checks GitHub Releases asynchronously on startup (and anytime via **System Tray → Check for Updates**) and prompts you before installing — safely preserving your `settings.json` and Spotify login.
- **Built for Gaming**
  - **Gaming Mode**: Low-GPU profile (`BelowNormal` process priority, zero shader overhead, `WS_EX_NOACTIVATE` so it never steals focus from borderless games).
  - **3-Way Mouse Click-Through**: `Off` | `Auto (Games)` | `Always` — plus smart camera-lock detection (`GetClipCursor`) so moving your in-game camera never accidentally opens Dynamic Island, while in-game menu cursors still work cleanly.
- **Real Spotify Controls**
  - Play/Pause, Skip, Seekable Progress Bar, Clickable Song/Artist (opens directly in Spotify), and Real-Time 7-Bar Spotify-Only Audio Spectrum.
  - **Optional One-Time Spotify PKCE Login**: Controls Spotify's real in-app volume slider, **Liked Songs** heart indicator, **Shuffle**, and **Repeat** (no client secret needed; falls back to Windows Core Audio per-app Spotify mixer automatically).

---

## Quick Start (Windows 10 / 11)

1. Download or clone this repository.
2. Open **Spotify** on your PC and play a song.
3. Double-click **`Launch Spotify Mini Player.vbs`** (launches silently with no PowerShell console window).
4. Click the **palette icon** on the widget (or right-click the **System Tray** icon) to open the 4-tab Customize menu:
   - **Style** — Card style, tint, opacity, custom RGB/hex colors, and fonts.
   - **Lyrics & FX** — 2-Line Lyrics, Movie Subtitles, subtitle size, Word FX, FX Intensity, and Bass Beat Bounce.
   - **Layout** — Widget size, screen corner snap (or drag anywhere), entrance animations, auto-hide timer, and Dynamic Island.
   - **Gaming** — Gaming Mode, 3-way Click-Through, and Spotify account login.
5. *(Optional)* Right-click the System Tray icon → **Start with Windows** to launch automatically on boot.

---

## Optional: Connect Spotify In-App Volume & Liked Songs

By default, the volume slider adjusts Spotify's Windows Volume Mixer level. To sync directly with **Spotify's in-app volume slider**, **Liked Songs heart**, **Shuffle**, and **Repeat**:

1. Go to the [Spotify Developer Dashboard](https://developer.spotify.com/dashboard) and create a free app.
2. Add this **Redirect URI** in your app settings:
   ```text
   http://127.0.0.1:8888/callback
   ```
3. Copy your app's **Client ID** (no Client Secret required — uses OAuth 2.0 PKCE).
4. In the widget, open **Customize → Gaming → Connect** and paste your Client ID to sign in once.

Your credentials are stored locally in `spotify_auth.json` (ignored by `.gitignore`).

---

## Project Structure

- `Launch Spotify Mini Player.vbs` — Silent background launcher (automatically replaces any older running instance).
- `SpotifyMiniPlayer.ps1` — Main WPF desktop widget, Win32/Core Audio interop, lyrics & Word-FX engine, and System Tray.
- `SpotifyOAuth.ps1` — One-time PKCE OAuth flow and non-blocking Spotify Web API helper.
- `.gitignore` — Keeps personal `spotify_auth.json` and `settings.json` out of Git.

---

## Requirements

- Windows 10 or Windows 11 (Windows PowerShell 5.1, built-in)
- Spotify Desktop app (`Spotify.exe`)

## License

MIT — see [LICENSE](LICENSE).
