# Mizuyomi

Mizuyomi 0.4 is a standalone SwiftUI app for tvOS 17 and later. **Home**, **Browse**, **Search**, and **Library** use the Apple TV directly. Favorites and watch progress are stored on the device.

## Install on Apple TV

1. Open a successful **Build tvOS IPA** run and download the **Mizuyomi-tvOS** artifact.
2. Extract `Mizuyomi-tvOS.ipa` and install it through ATVLoadly with your existing tvOS signing setup.
3. Open **Mizuyomi** and choose a series. **Home → Settings → Play HLS Demo** exercises the native player with [Apple's demonstration stream](https://developer.apple.com/streaming/examples/).

## Local tvOS builds

Run `bash scripts/build-tvos.sh` in the project checkout on macOS with Xcode and the tvOS SDK installed. The same script produces `build/Mizuyomi-tvOS.ipa` in GitHub Actions.

The optional [macOS VM](https://github.com/dockur/macos) requires a compatible host with KVM and appropriate Apple licensing. Run `docker compose -f compose.macos.yaml up -d` on that host and open `http://127.0.0.1:8006` there. Complete macOS setup, install a compatible Xcode with tvOS support, and copy or clone the project into the guest before running the build script. Docker Desktop on the current Windows PC lacks `/dev/kvm`.

## Sources and playback

The app ships with adapters for **AnimeKai**, **AnimePahe**, and **Anime-Sama** at `anime-sama.to`. A source can be disabled from Settings. The series screen shows the season and language editions returned by the source, including **VF** and **VOSTFR**. The app reads compatible HLS and MP4 streams returned by accessible player endpoints, including HLS URLs embedded in AnimeKai's player responses. AnimePahe requests may be refused with HTTP 403.

Home and Browse show a **Latest** shelf per source. Open **See All** to browse the latest episodes, switch to **Most Viewed** on AnimeKai, or sort Anime-Sama by title or AniList rating.

Episode lists start with the newest release. Hold Select on an episode to change its watched status. Playback marks an episode watched at 80%. **Play Next Episode** and autoplay advance in chronological order.

**Skip Opening** jumps ahead 80 seconds. It appears automatically during the first three minutes and is also available in the player controls. **Mizuyomi Subtitles** controls external tracks, including translated Danish. **Subtitle Position** moves them to the top, bottom or either side, with a quarter turn for side viewing. Embedded tracks use the system subtitle controls.

If a stream fails before playback begins, the player tries the remaining mirrors in order. **Quality** appears when the source returns multiple playable streams. The speed control remembers your choice between 1× and 3×. Back returns to the episode list.

The app uses a loopback media relay on the Apple TV for compatible streams that require request headers. The relay presents AnimeKai's PNG-wrapped video segments to AVPlayer as MPEG transport streams. Browsing, search, and playback require internet access. Local favorites and progress remain available offline.

For the design and planned follow-ups, see the [standalone design](docs/standalone-tvos-design.md). The [Miwayomi guide](docs/miwayomi-subtitles.md) covers the Docker browser app and local Danish translation.

## Third-party code

The Apple TV target uses [SwiftSoup](https://github.com/scinfu/SwiftSoup) (MIT). AnimeKai's request and player response formats are adapted from [Yuzono's AnikotoTheme](https://github.com/yuzono/anime-extensions/tree/master/lib-multisrc/anikototheme) (Apache 2.0). Both licenses are included with the app.
