# Fetcha on iPhone and iPad

Assessment written December 2026 against Apple's [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/), last updated October 16, 2026. This is a reading of published rules, not legal advice.

## Conclusion

The Mac app cannot be ported to the App Store. A different app that shares its name and spirit can be proposed: a media library that downloads only from sources that permit it.

## What rules out a port

| Obstacle | Source |
| --- | --- |
| Apps may not "include the ability to save, convert, or download media from third-party sources (such as Apple Music, YouTube, SoundCloud, Vimeo, etc.) without explicit authorization from those sources." | Guideline 5.2.3 |
| Apps may not "download, install, or execute code which introduces or changes features or functionality of the app." yt-dlp has to be updated often to keep working. | Guideline 2.5.2 |
| Fetcha runs yt-dlp as a separate process. Foundation's `Process` is available on macOS and Mac Catalyst, not iOS. | [Apple documentation](https://developer.apple.com/documentation/foundation/process) |

The Mac App Store has the same content rule. It also requires sandboxing (2.4.5(i)), forbids downloading additional code (2.4.5(iv)), and forbids other update mechanisms (2.4.5(vii)). The Mac app should remain a direct download.

## What to build instead

**Fetcha Library**: copy or share a link, get the file, play it anywhere.

- Podcasts and other feeds whose publishers offer the files for download.
- Direct links to media files the user owns or is licensed to use.
- Import from Files, including a folder the Mac app saves to in iCloud Drive.
- Offline playback, background audio, Picture in Picture, playlists, and history.

It has to be useful alone, because guideline 4.2.3(i) says an app "should work on its own without requiring installation of another app to function." The Mac connection can only be an extra.

"Send this link to my Mac" would keep the original experience on the phone. Its approval is uncertain, since a reviewer could treat it as facilitating what 5.2.3 forbids. Leave it out of the first submission.

## What can be shared

- Usable now or with small changes: `LinkFinder`, `RSSFeedParser`, the `VideoInfo` and history models, the theme.
- Mac only: everything in `Services/Engine`, `YTDLPService`, `DownloadQueue`, and the clipboard watcher.
- New: a `URLSession` background downloader, an AVKit player, a share extension, and a library screen.

## Order of work

1. Move the shared files into a Swift package used by the Mac app.
2. Build import, library and playback. This is worth having even if downloading is cut in review.
3. Add podcast feeds and direct links, with an explicit list of what is accepted. Refuse known streaming sites.
4. Test with TestFlight, then submit with review notes that state where content comes from.

## Open questions

- Whether App Review accepts general direct-link downloads. The guideline asks for authorization on request, and an app cannot prove that for arbitrary links. Podcasts alone are the lower-risk first version.
- Whether the name helps. Users who know Fetcha as a YouTube downloader may expect that on iOS.
