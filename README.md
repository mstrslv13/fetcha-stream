# Fetcha Stream

Fetch streaming media as easy as CMD+C! Simple, modern and powerful. Download straight from your web browser.

[<img width="153" height="153" alt="image" src="https://github.com/user-attachments/assets/c0f70713-83e4-4688-9a63-22f87681062d" />](https://buymeacoffee.com/mstrslva) [<img width="545" height="153" alt="yellow-button" src="https://github.com/user-attachments/assets/a801152e-2487-420e-bb08-96018d5b08cf" />](https://buymeacoffee.com/mstrslva)

![macOS](https://img.shields.io/badge/macOS-14.6%2B-blue)
![Swift](https://img.shields.io/badge/Swift-5.0-orange)
![Version](https://img.shields.io/badge/version-1.3.0-green)
![License](https://img.shields.io/badge/license-Commercial-red)

Built with Swift and SwiftUI, Fetcha provides a beautiful native interface for yt-dlp with browser cookie support and advanced features.  The app follows the VLC model: simple for beginners, powerful when needed.

Whether you're saving tutorials for offline viewing, archiving content, or building a media library, Fetcha makes it simple. No command line knowledge required – just copy the video URL from your browser and the download will begin.

## Features

### Core Features
- 📦 **Copy and go!** - `⌘C` a video URL and... done. It's that easy.
- 🎬 **Download videos from YouTube, X** and 1000+ sites
- 📊 **Multiple quality options** - Choose your preferred resolution and container format
- 🎯 **Queue management** - Download multiple videos concurrently
- 🍪 **Browser cookie support** - Access private/age-restricted content
- 📜 **Download history** - Track and search all your downloads
- 🔒 **Privacy mode** - Download without saving history
- 🖼️ **Post-processing** - Extract audio files automatically in wav, mp3, flac, m4a, ogg, and opus formats
- ⚡ **Optimized performance** - Native SwiftUI, minimal CPU and memory usage

### The engine
- **Visible** - The bottom bar shows which yt-dlp is in use and whether anything needs attention. Click it for versions, sources and file locations.
- **Current** - Fetcha checks daily and installs updates to yt-dlp, Deno and ffmpeg itself. Both settings can be turned off in Preferences > Engine.
- **Checked** - Each download is compared with the publisher's SHA-256 checksum and test-run before it is used. If it fails, the previous copy stays in use.
- **Separate** - Fetcha keeps its copies in `~/Library/Application Support/fetcha.stream/engine`. It uses the newest working copy on the Mac and never changes copies installed by Homebrew.

## Installation

### Quick Install (Recommended)

1. **Download Fetcha** from [Releases](https://github.com/mstrslv13/fetcha-stream/releases)
2. **Open the DMG** and drag Fetcha to your Applications folder
3. **Launch Fetcha** - it will guide you through everything else!

### First launch

Setup is one page. It lists the three tools Fetcha uses, installs whatever is missing, and asks which browser's sign-ins to use, if any.

| Tool | Why it is needed | Installed by Fetcha from |
| --- | --- | --- |
| yt-dlp | Finds and downloads the media | yt-dlp's GitHub releases |
| Deno | YouTube support in yt-dlp | Deno's GitHub releases |
| ffmpeg | Merges video and audio, converts files | [Martin Riedl's signed Mac builds](https://ffmpeg.martin-riedl.de), because the ffmpeg project publishes only source code |

## Building from Source

### Requirements
- Xcode 16 or later
- macOS 14.6 or later

### Build Steps

1. Clone the repository:
```bash
git clone https://github.com/mstrslv13/fetcha-stream.git
cd fetcha-stream
```

2. Open in Xcode:
```bash
open yt-dlp-MAX.xcodeproj
```

3. Build and run (⌘R)

## Usage

1. **Add a video**: Copy a Youtube URL and Fetcha automates the rest
2. **Select quality**: Choose your preferred format in preferences
3. **Queue downloads**: Add multiple videos to download concurrently
4. **Monitor progress**: Track downloads in real-time
5. **Access history**: View and search all past downloads

### Keyboard Shortcuts

- `⌘C` in your browser - Copy a link; Fetcha adds it
- `⇧⌘V` - Add the copied link yourself
- `⌘O` - Import links from a file
- `⇧⌘H` - History
- `⇧⌘I` - Details
- `⌥⌘I` - Dev Tools
- `⌘,` - Preferences

## Privacy Mode

Enable Privacy Mode to:
- Prevent saving download history
- Clear clipboard monitoring
- Remove temporary data after downloads

## Browser Cookie Support

Fetcha can use cookies from your installed browsers to download:
- Private videos
- Age-restricted content
- Member-only content

Supported browsers:
- Safari
- Chrome
- Firefox
- Brave
- Edge

## Troubleshooting

### A download fails
Fetcha shows the reason yt-dlp gave. Open Preferences > Engine first and press Check Now, because an outdated yt-dlp or a missing Deno is a common cause.

### Video and audio are not merged
ffmpeg is missing. Install it from Preferences > Engine.

### App won't open
Right-click the app and select "Open", then click "Open" in the dialog.

## Contributing

Contributions are welcome! Please feel free to submit a Pull Request.

## License

This software uses a dual licensing model:
- **Free** for personal, educational, and non-profit use
- **Commercial license required** for business use

See the [LICENSE](LICENSE) file for details.

## Acknowledgments

- [yt-dlp](https://github.com/yt-dlp/yt-dlp) - The powerful download engine
- [FFmpeg](https://ffmpeg.org/) - For media processing

## Support

For issues and feature requests, please use the [GitHub Issues](https://github.com/mstrslv13/fetcha-stream/issues) page.

---

**Fetcha** - Simple for beginners, powerful for nerds.
