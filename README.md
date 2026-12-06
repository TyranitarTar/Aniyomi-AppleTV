# Anime TV

Anime TV 0.3 is a standalone SwiftUI app for tvOS 17 and later. **Home**, **Browse**, **Search**, and **Library** use the Apple TV directly. Favorites and watch progress are stored on the device.

## Install on Apple TV

1. Open a successful **Build tvOS IPA** run and download the **AnimeTV-tvOS** artifact.
2. Extract `AnimeTV-tvOS.ipa` and install it through ATVLoadly with your existing tvOS signing setup.
3. Open **Anime TV** and choose a series. **Home → Settings → Play HLS Demo** exercises the native player with [Apple's demonstration stream](https://developer.apple.com/streaming/examples/).

## Sources and playback

The app ships with adapters for **AnimeKai**, **AnimePahe**, and **Anime-Sama** at `anime-sama.to`. A source can be disabled from Settings. The series screen shows the season and language editions returned by the source, including **VF** and **VOSTFR**. The app reads compatible HLS and MP4 streams returned by accessible player endpoints, including HLS URLs embedded in AnimeKai's player responses. AnimePahe requests may be refused with HTTP 403.

Home and Browse show a **Latest** shelf per source. Open **See All** to browse the latest episodes, switch to **Most Viewed** on AnimeKai, or sort Anime-Sama by title or AniList rating.

Open an episode to start playback. If a stream fails before playback begins, the player tries the remaining mirrors in order. **Quality** appears when the source returns multiple playable streams. The speed control remembers your choice between 1× and 3×. Available subtitles turn on automatically. Back returns to the episode list. At the end of an episode, use **Play Next Episode** or enable autoplay in Settings.

The app uses a loopback media relay on the Apple TV for compatible streams that require request headers. The relay presents AnimeKai's PNG-wrapped video segments to AVPlayer as MPEG transport streams. Browsing, search, and playback require internet access. Local favorites and progress remain available offline.

For the design and planned follow-ups, see the [standalone design](docs/standalone-tvos-design.md). The Docker files in this repository support the prior Miwayomi client. Its last release is commit `e18fe94`.

## Aniyomi on Android

The [Android extension project](aniyomi/README.md) contains AnimeKai, AnimePahe, and Anime-Sama. Add the signed feed URL in Aniyomi under **Settings → Browse → Extension repos**. [Anime TV Extensions](https://github.com/TyranitarTar/AnimeTV-Aniyomi-Repo)

```text
https://raw.githubusercontent.com/TyranitarTar/AnimeTV-Aniyomi-Repo/repo/index.min.json
```

## Third-party code

The Apple TV target uses [SwiftSoup](https://github.com/scinfu/SwiftSoup) (MIT). AnimeKai's request and player response formats are adapted from [Yuzono's AnikotoTheme](https://github.com/yuzono/anime-extensions/tree/master/lib-multisrc/anikototheme) (Apache 2.0). Both licenses are included with the app.
