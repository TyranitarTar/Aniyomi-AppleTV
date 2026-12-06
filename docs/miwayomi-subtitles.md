# Danish subtitles in Miwayomi

Miwayomi `0.2.9-repair.4` adds local English-to-Danish translation to the browser player. Choose **Danish (translated)** in **Subtitles** on episodes with an English text track. **Translation quality** applies to the current episode. Open the gear menu and go to **Subtitles** to set the default for future episodes, enable automatic Danish translation, or change whether English appears while translation catches up. These choices are saved in the browser.

| Preset | Processing |
|---|---|
| Balanced (default) | One draft with nearby cues and a terminology guide. Retries missing or suspicious lines. |
| Proofread | One draft followed by a bilingual proofreading pass. |
| Max | Two drafts followed by a comparison and correction pass. |

All three presets use the same local `Hy-MT3-7B-Q4_K_M.gguf` model. Cue timings stay in the browser. Miwayomi sends a small batch of subtitle text to the model as playback moves through the episode. When the translator is unavailable, the player shows the source subtitles.

## Start the translator on Windows

From the repository root, run these commands with Docker Desktop running. By default the script looks for the Vulkan `llama-server.exe` and model under `.build/hy-mt3-benchmark/`. Pass `-Runtime` and `-Model` if you keep them elsewhere.

```powershell
& .\backend\Start-SubtitleModel.ps1
docker compose up -d --build
```

The script starts the model as a background process on Windows loopback. Run it again after restarting Windows before using translation. Docker Desktop connects to it through `host.docker.internal` using credentials generated in the ignored `.build` folder. **Settings → Subtitles** shows whether Miwayomi can reach the translator.
