# Anime TV Extensions for Aniyomi

| Extension | Lang | Editions |
| --- | --- | --- |
| AnimeKai (Anime TV) | EN | Streams and subtitles supplied by `animekaitv.to` |
| Anime-Sama (Anime TV) | FR | VF and VOSTFR from `anime-sama.to` |

These are Android extensions for Aniyomi. Their Kotlin adapters reuse the site behavior learned in Miwayomi and the standalone Apple TV client, including AnimeKai player responses, per-mirror headers, and Anime-Sama season and episode parsing. Anime-Sama puts both languages in the video list for one episode, with one progress entry across languages. Each extension has its own package and source ID so it can coexist with similarly named extensions.

## Build and test

Use JDK 17, Gradle 8.5, Android SDK Platform 34, and Build Tools 34.0.0. From this directory, run `gradle assembleDebug`. The two APKs are in `build/outputs/apk`. The GitHub Actions workflow also builds both APKs and packages a debug feed artifact on extension changes.

Install the debug APKs in Aniyomi and check Popular, Latest, search, details, and episode discovery for both sources. Test playback, seeking, and subtitles in AnimeKai, including an HLS playlist with PNG-prefixed segments. The Android extension supplies the playlist and its headers to Aniyomi. Apple TV's AVPlayer relay is platform-specific, so verify how Aniyomi's player handles these segments before release. In Anime-Sama, check a title with both VF and VOSTFR and a title with multiple seasons. Confirm progress follows the episode when switching languages and that playback can use another mirror if the first fails.

## Distribution

The [public distribution repo](https://github.com/TyranitarTar/AnimeTV-Aniyomi-Repo) hosts `index.min.json`, `repo.json`, `apk/`, and `icon/` at the root of its `repo` branch. In Aniyomi, add this URL under **Settings → Browse → Extension repos**:

```text
https://raw.githubusercontent.com/TyranitarTar/AnimeTV-Aniyomi-Repo/repo/index.min.json
```

Dispatch **Build Aniyomi extensions** with **release** enabled to create a signed candidate. The workflow reads `ANIYOMI_SIGNING_KEY_BASE64`, `ANIYOMI_KEYSTORE_PASSWORD`, `ANIYOMI_KEY_ALIAS`, and `ANIYOMI_KEY_PASSWORD`. Keep the signing key for future updates and raise the extension's `versionCode` and matching `versionName` in the Gradle file for each release. `package_feed.py` verifies the APK signatures and records the shared signer fingerprint in `repo.json`.

Publish a verified release candidate to the distribution repo's `repo` branch in one commit so the index and its referenced files become available together.

The AnimeKai adapter includes a Kotlin port of the Apple TV implementation based on Yuzono's AnikotoTheme. License and attribution are in the [third-party notices](../AppleTV/ThirdPartyLicenses.txt).
