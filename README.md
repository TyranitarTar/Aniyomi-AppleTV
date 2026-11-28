# Aniyomi-AppleTV

Anime TV is a native tvOS 17+ client for a self-hosted [Miwayomi](https://github.com/SeoMavares/miwayomi) backend. The built-in Apple HLS demo works without a backend. The native player offers 1× through 3× in 0.25× steps and remembers the last speed you select. Speeds above 2× depend on stream support.

## Install on Apple TV

1. Open the **Build tvOS IPA** GitHub Actions run and download the **AnimeTV-tvOS** artifact.
2. Extract `AnimeTV-tvOS.ipa` from the artifact ZIP and upload it in ATVLoadly using your existing signing setup.
3. Launch **Anime TV**, open **Settings → Play HLS Demo**, and confirm that the Siri Remote can select 2×, pause, and resume.

The runner builds an arm64 device app using the `appletvos` SDK. ATVLoadly handles device signing and provisioning.

## Start Miwayomi on Windows

Set `MIWAYOMI_LAN_IP` to the Windows PC’s IPv4 address on the same network as the Apple TV.

```powershell
$env:MIWAYOMI_LAN_IP = '192.168.1.10'
docker compose up -d
```

Open `http://192.168.1.10:4567` on the PC, substituting your address. Install and configure an anime extension through Miwayomi’s web interface. In Anime TV, open **Settings**, enter the same URL, and choose **Save & Connect**. The app checks the connection before opening **Browse**. Select a source to browse, search, or choose an episode.

On a fresh installation the app tries `http://192.168.1.80:4567`. Use **Settings** to change the address. The app uses the last saved address on subsequent launches.

On a show’s detail screen, use **Add to Favorites**. The **Library** tab loads saved anime from the connected Miwayomi server, including anime favorited in its browser interface.

The Compose service persists extensions and preferences in its `data` volume. Its gateway keeps rewritten HLS playlist and segment links on the same origin. The app passes stream headers and the source ID to Miwayomi, which makes upstream requests and handles byte ranges. AVPlayer handles compatible HLS and direct files. A source’s availability and stream formats determine whether each episode can play.

Opening an episode takes you directly to the player and starts the highest quality reported by the source. When there are multiple streams, use **Quality** in the playback controls to switch at the current position. Press Back to return to the episode list. Subtitles turn on automatically when available, with a preference for full dialogue in the device language, then English. Use **Source Subtitles** in the playback controls to choose another external track or turn it off. WebVTT, SRT, and ASS dialogue text are supported. ASS typography, positioning, and animation are omitted. The Docker gateway presents compatible static H.264/AAC DASH streams, such as AnimeOnsen, as HLS without transcoding. It also serves MP4 streams with the length and range headers that AVPlayer needs for seeking.

The Docker build uses the [M-Extension-Server v1.1.1 headless converter](https://github.com/kodjodevf/M-Extension-Server/releases/tag/ios-runtime-v11) for anime APKs. It rebuilds previously generated anime JARs so extensions that failed JVM verification can register. Existing APKs, preferences and the Miwayomi API stay in place. The container builds the converter integration from source and downloads the checksum-pinned upstream JAR.

In Miwayomi’s browser player, use **Subtitles** under the video when the selected stream supplies external tracks. The player supports WebVTT, SRT and dialogue text from ASS files. ASS positioning, fonts and karaoke effects are omitted.

## Later

- [ ] Add optional offline English-to-Danish subtitle translation. Translate upcoming dialogue on the Windows backend while the episode plays, preserve subtitle timing, and cache completed translations.
