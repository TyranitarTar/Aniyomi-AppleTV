# Standalone Anime TV

Anime TV opens to your shows and plays directly from three built-in sources. The Apple TV handles search, stream resolution, playback, favorites, and watch progress. Streaming requires internet access. Installation and app updates continue through the existing tvOS IPA workflow.

## Navigation

Use the native tvOS tab bar with **Home**, **Browse**, **Search**, and **Library**. A gear on Home opens **Settings**. Each tab keeps its scroll position and last focused item during the session.

| Screen | What you see | Primary action |
|---|---|---|
| **Home** | A wide artwork banner, Continue Watching, Favorites, and fresh entries from the three sources | Resume the current episode |
| **Browse** | All, AnimeKai, AnimePahe, and Anime-Sama source filters, followed by poster shelves or a grid | Open a series |
| **Search** | The tvOS keyboard, results from enabled sources, and source filters | Open a matching series |
| **Library** | Favorites and Continue Watching views with episode progress and watched indicators | Resume, replay, or remove a saved show |
| **Series details** | Artwork, synopsis, source, season, language version, and episodes | Resume or play an episode |
| **Player** | Native transport controls with Speed, Quality, and Subtitles where available | Watch, seek, or switch between available streams |
| **Settings** | Source preferences, subtitle and language defaults, playback options, and version | Adjust defaults or check a source |

## Home

Keep the blue fox and use a midnight-navy interface with white type and icy-blue focus accents. Let anime artwork provide most of the color. Use an edge-to-edge backdrop with a dark gradient behind the title, two large actions, landscape cards for progress, and portrait posters for the library. Place the focus highlight on the active control and reserve space for it to grow.

![Home concept showing a resume banner, Continue Watching, Favorites, and the four navigation tabs](standalone-tvos-home.png)

```text
  Anime TV       HOME     Browse     Search     Library             ⚙

  Lanterns at Dusk                                      [ wide artwork ]
  Season 1 · Episode 4
  [ ▶ Resume Episode 4 ]   [ Series Details ]

  Continue Watching
  [ episode + progress ]   [ episode + progress ]   [ episode + progress ]

  Favorites
  [ poster ]  [ poster ]  [ poster ]  [ poster ]  [ poster ]  [ See All ]

  New on AnimeKai
  New on AnimePahe
  New on Anime-Sama
```

- Feature the most recently watched unfinished episode. On a fresh install, feature a source title with **View Series**. Use **Browse Sources** if no featured title is available.
- Keep each source row independent. A failed request in one row shows a retry for that source. An unavailable source can still have saved shows in the library.
- Show the Favorites shelf near the top. With an empty library, offer **Browse** and **Search**. Hide Continue Watching until an episode has progress.
- On the Siri Remote, left and right move along a row, up and down move between rows, and Select opens the focused item. Back from a detail or modal returns to the originating episode, card, or tab and restores focus. Use VoiceOver labels that include the title, edition, and progress where useful. [Apple TV focus guidance](https://developer.apple.com/design/human-interface-guidelines/focus-and-selection/)

## Browse and Search

**Browse** starts on **All**, with a shelf for each enabled source. Selecting a source opens its catalogue in a poster grid. Use **Latest** and **Popular** when the source provides those feeds. Show the source on cards where they appear together.

**Search** runs one query across all three sources. Show results as they arrive, grouped by source so a preview title and its language are easy to identify. Preserve the query and filters on Back. Include an **Anime-Sama** filter to find French releases quickly. Each source can be retried independently.

| Source | Edition to show in the interface | Adapter reference |
|---|---|---|
| **AnimeKai** | English-subtitled catalog where available. Display the audio and subtitle options reported for the selected episode. | [AnimeKai extension source](https://github.com/yuzono/anime-extensions/tree/master/src/en/kotokai) |
| **AnimePahe** | English-subtitled catalog where available. Show fixed or embedded subtitles according to what the stream provides. | [AnimePahe extension source](https://github.com/yuzono/anime-extensions/tree/master/src/en/animepahe) |
| **Anime-Sama** | **VF** for French dub and **VOSTFR** for original audio with French subtitles. The selected edition stays visible on details and in Continue Watching. | [Anime-Sama at anime-sama.to](https://anime-sama.to/) |

## Series details and playback

```text
  [ Poster ]  Series title                     Anime-Sama
              Season 1   [ VOSTFR ] [ VF ]
              [ ▶ Resume Episode 4 ] [ ♥ Favorited ]
              Synopsis

              Episodes
              1  Episode title                       Watched
              2  Episode title                       Watched
              3  Episode title                       Watched
              4  Episode title                       12:08 left
              5  Episode title
```

- The season and edition selectors show the choices the source returned. Keep specials and films in their own entries where the source exposes them. Remember a chosen edition per show.
- Opening an episode goes straight into playback using the highest reported compatible quality. **Quality** lives in the native playback controls. Changing streams keeps the position and playback speed when the streams share a timeline. Label each stream or mirror clearly when more than one has the same resolution.
- Preserve the saved speed and discrete 1×–3× choices. **Subtitles** lists available tracks and **Off**. If subtitles are part of the picture, show **Fixed subtitles** in the episode information. Keep audio and subtitle preferences separate from the selected VF or VOSTFR edition.
- Save progress as the episode plays and when leaving it. Resume returns to that position. At the end, mark the episode watched and offer **Play Next Episode** when the current season and edition have a next episode. Autoplay is opt-in. Let the viewer mark an episode watched or unwatched.
- Back from playback returns to the episode list and focuses the episode just watched. Back again returns to the card or search result that opened the show.

## Library

**Library** is the durable view of Favorites and Continue Watching. To save a show, find it in Browse or Search, open its detail screen, and choose **Add to Favorites**. Offer sort by recently added, recently watched, or title. A show that becomes unavailable retains its saved episode and progress.

Identify shows by source and stable show ID. Keep episode and edition identifiers with watch progress. Ask the viewer to confirm cross-source matches before linking progress across sources. Episode numbering can differ between catalogues.

## Settings and failure states

| When | App behavior |
|---|---|
| First launch | Open Home and browse immediately. Source preferences and language choices live in Settings. |
| A source is slow or down | Keep browsing and local library available. Show which source failed and offer **Retry**. |
| Playback fails | Offer **Try Another Stream**, **Retry**, and **Back to Episodes**. Keep the saved position. |
| An edition or subtitle track is missing | Show the editions or tracks the episode actually provides. Keep a saved edition visible if it is temporarily unavailable. |
| The TV is offline | Keep Favorites and watch progress readable. Show a clear message when the viewer tries to browse or play. |

Settings includes source enablement, preferred source, preferred Anime-Sama edition, subtitle language and default behavior, playback speed, and autoplay. The app can show a compact source status view with the time of its last successful request.

## Implementation sequence

1. **Standalone playback proof.** Start with AnimeKai. On the actual Apple TV, with the PC off, verify search, episode discovery, starting a permitted stream, seeking, quality switching, and subtitles with representative samples. Confirm support for the required request headers and media formats before committing to the adapter.
2. **Native shell and local library.** Reuse the current AVKit player and Siri Remote navigation work. Build Home, series details, Favorites, Continue Watching, and the compact watch-progress store. Keep library records small and poster/catalogue caches disposable. tvOS warns at 512 KB and terminates the app at 1 MB of user defaults, so enforce a storage budget and cap playback history. [Apple’s tvOS storage limits](https://developer.apple.com/documentation/foundation/userdefaults/sizelimitexceedednotification)
3. **AnimePahe and Anime-Sama.** Add each adapter behind the same catalogue, search, details, episodes, and stream interfaces. Validate each source on-device. For Anime-Sama, check at least one VF and one VOSTFR edition, including the season and episode labels and how captions reach the player.
4. **Release.** Verify that adding and removing favorites works from Browse and Search, the library remains accessible offline, and Back navigation works from each tab. Build a single standalone IPA and test it on the third-generation Apple TV 4K.

The three adapters ship with the app, and changes to their logic ship in app updates. Preserve native HLS and MP4 playback wherever it works. If a source needs extra request handling, validate an in-process media proxy on tvOS against representative streams. Treat site changes and embed compatibility as source-specific maintenance.

## Later

- Offline English-to-Danish subtitles stay in the backlog. A standalone version would need a separate on-device feasibility test before it could carry over the previously discussed PC translation approach.
- Consider backup and restore, cross-device sync, and subtitle search after the local library and playback workflows are stable.
