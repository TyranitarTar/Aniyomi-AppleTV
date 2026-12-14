# Mizuyomi Android

| Extension | Lang | Editions |
| --- | --- | --- |
| AnimeKai (Mizuyomi) | EN | Streams and subtitles supplied by `animekaitv.to` |
| AnimePahe (Mizuyomi) | EN | English-subtitled catalogue and playback from `animepahe.ng` |
| Anime-Sama (Mizuyomi) | FR | VF and VOSTFR from `anime-sama.tv` |

These are Android extensions for Aniyomi. Their Kotlin adapters reuse the site behavior learned in Miwayomi and the standalone Apple TV client, including AnimeKai player responses, per-mirror headers, and Anime-Sama season and episode parsing. Anime-Sama puts both languages in the video list for one episode, with one progress entry across languages. Each extension has its own package and source ID so it can coexist with similarly named extensions.

## 14.5

- Anime-Sama now uses anime-sama.tv. Existing library entries keep their source ID and relative paths.
- AnimeKai reuses episode server IDs for five minutes and checks up to four mirrors concurrently. SUB and DUB options retain their display order.
- AnimePahe remains on 14.4.

## 14.4

All three extensions now use the Mizuyomi name in Android and Aniyomi. Update the installed extensions in place. Keep the existing package names, source IDs and signing key for future releases so saved titles stay linked.

## 14.3

- AnimeKai labels SUB and DUB mirrors, prioritizes streams with English captions and loads a local copy of English WebVTT into Aniyomi's mpv player. The network track remains selectable.
- AnimePahe sends Blogger playback headers and offers the lower-bandwidth stream first. Select 720p for HD when available.
- The feed is now called Mizuyomi Android. Package IDs, source IDs, signing key and Anime-Sama 14.2 are unchanged.

## 14.2

- Add AnimePahe using the AnimePahe.ng catalogue and player flow from the Apple TV implementation.
- Use the icon published by each source in both the APK and the Aniyomi feed.
- Use Anime-Sama's portrait art and prefer an available English alternate title. The original title remains the fallback when the English title cannot be identified.

## Build and test

Use JDK 17, Gradle 8.5, Android SDK Platform 34, and Build Tools 34.0.0. From this directory, run `gradle assembleDebug`. The three APKs are in `build/outputs/apk`. The GitHub Actions workflow also builds the APKs and packages a debug feed artifact on extension changes.

Install the debug APKs in Aniyomi and check Popular, Latest, search, details, and episode discovery for each source. Test playback, seeking, and subtitles in AnimeKai, including an HLS playlist with PNG-prefixed segments. The Android extension supplies the playlist and its headers to Aniyomi. Apple TV's AVPlayer relay is platform-specific, so verify how Aniyomi's player handles these segments on Android. In Anime-Sama, check a title with both VF and VOSTFR and a title with multiple seasons. Confirm progress follows the episode when switching languages and that playback can use another mirror if the first fails. Check the English title and portrait poster on *Doumo, Sukina Hito ni Horegusuri wo Irai Sareta Majo Desu*. For AnimePahe, check an episode with the Blogger player.

## Distribution

The [public distribution repo](https://github.com/TyranitarTar/Mizuyomi-Android) hosts `index.min.json`, `repo.json`, `apk/`, and `icon/` at the root of its `repo` branch. In Aniyomi, add this URL under **Settings → Browse → Extension repos**:

```text
https://raw.githubusercontent.com/TyranitarTar/Mizuyomi-Android/repo/index.min.json
```

Dispatch **Build Mizuyomi Android extensions** with **release** enabled to create a signed candidate. The workflow reads `ANIYOMI_SIGNING_KEY_BASE64`, `ANIYOMI_KEYSTORE_PASSWORD`, `ANIYOMI_KEY_ALIAS`, and `ANIYOMI_KEY_PASSWORD`. Keep the signing key for future updates and raise the extension's `versionCode` and matching `versionName` in the Gradle file for each release. `package_feed.py` verifies the APK signatures and records the shared signer fingerprint in `repo.json`.

Publish a verified release candidate to the distribution repo's `repo` branch in one commit so the index and its referenced files become available together.

The AnimeKai adapter includes a Kotlin port of the Apple TV implementation based on Yuzono's AnikotoTheme. License and attribution are in the [third-party notices](../AppleTV/ThirdPartyLicenses.txt).
