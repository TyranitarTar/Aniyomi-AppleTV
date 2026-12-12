# Danish subtitles in Miwayomi

Miwayomi `0.2.9-repair.4` and Anime TV `0.3.3` share the same local English-to-Danish translator. Choose **Danish (translated)** on episodes with an English text track. The **Translation Quality** selection applies to the current episode.

On Apple TV, open **Settings → Danish Translation** to check the Miwayomi server address, choose a default preset, or enable automatic Danish subtitles. The default server is `http://192.168.1.80:4567`. In Mizuyomi 0.4, open **Mizuyomi Subtitles → Danish (translated)** to enable translation for the current episode. The **Translation Quality** menu then appears in the player controls.

In the browser, open **Settings → Subtitles** to change the default and automatic translation settings. Choose **Danish (translated)** in the player's **Subtitles** control. Settings are saved separately on Apple TV and in each browser.

| Preset | Processing |
|---|---|
| Balanced (default) | One draft with nearby cues and a terminology guide. Retries missing or suspicious lines. |
| Proofread | One draft followed by a bilingual proofreading pass. |
| Max | Two drafts followed by a comparison and correction pass. |

All three presets use the same local `Hy-MT3-7B-Q4_K_M.gguf` model. The player keeps the original cue timestamps and sends batches of subtitle text ahead of playback. Both players can show English while Danish is being prepared and fall back to English if the translator is unavailable.

## Start the translator on Windows

From the repository root, run these commands with Docker Desktop running. By default the script looks for the Vulkan `llama-server.exe` and model under `.build/hy-mt3-benchmark/`. Pass `-Runtime` and `-Model` if you keep them elsewhere.

```powershell
& .\backend\Start-SubtitleModel.ps1
docker compose up -d --build
```

The script starts the model as a background process on Windows loopback. Run it again after restarting Windows before using translation. Docker Desktop connects to it through `host.docker.internal` using credentials generated in the ignored `.build` folder. **Settings → Subtitles** shows whether Miwayomi can reach the translator.
