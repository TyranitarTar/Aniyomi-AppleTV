// The browser keeps cue timing and subtitle selection. The local model only receives text.
const subtitleTranslationEndpoint = "/api/v1/subtitle-translation";
const subtitlePreferenceKey = "miwayomi.subtitleTranslation";
const subtitlePresets = {
  balanced: "Balanced",
  proofread: "Proofread",
  max: "Max",
};
const translatedSubtitleTracks = new WeakMap();

function subtitlePreferences() {
  let saved;
  try { saved = JSON.parse(localStorage.getItem(subtitlePreferenceKey)); } catch {}
  return {
    preset: Object.hasOwn(subtitlePresets, saved?.preset) ? saved.preset : "balanced",
    automatic: saved?.automatic === true,
    fallback: saved?.fallback !== false,
  };
}

function makeSubtitlePresetSelect(selected) {
  const control = document.createElement("select");
  for (const [value, label] of Object.entries(subtitlePresets)) {
    control.append(new Option(label, value));
  }
  control.value = selected;
  return control;
}

function addSubtitleSettings(box) {
  const preferences = subtitlePreferences();
  const group = document.createElement("div");
  group.className = "settings-group";
  group.innerHTML = "<h4>Subtitles</h4>";

  function addSetting(section, title, help, control) {
    const row = document.createElement("label");
    row.className = "setting-row";
    const label = document.createElement("span");
    label.className = "st-lbl";
    const name = document.createElement("b");
    name.textContent = title;
    label.append(name);
    if (help) {
      const detail = document.createElement("span");
      detail.textContent = help;
      label.append(detail);
    }
    row.append(label, control);
    section.append(row);
  }

  function checkbox(checked, onChange) {
    const control = document.createElement("input");
    control.type = "checkbox";
    control.checked = checked;
    control.addEventListener("change", () => onChange(control.checked));
    return control;
  }

  function save(key, value) {
    localStorage.setItem(subtitlePreferenceKey, JSON.stringify({ ...subtitlePreferences(), [key]: value }));
  }

  const preset = makeSubtitlePresetSelect(preferences.preset);
  preset.addEventListener("change", () => save("preset", preset.value));
  addSetting(group, "Default translation preset",
    "Balanced translates with context. Proofread checks the draft. Max compares two drafts.", preset);
  addSetting(group, "Automatically translate to Danish", "Uses the local model when an episode offers English subtitles.",
    checkbox(preferences.automatic, (checked) => save("automatic", checked)));
  addSetting(group, "Show English while waiting", "Applies while Danish cues are being prepared.",
    checkbox(preferences.fallback, (checked) => save("fallback", checked)));

  const modelStatus = document.createElement("p");
  modelStatus.className = "cf-help";
  modelStatus.textContent = "Checking the local translator…";
  group.append(modelStatus);
  fetch(subtitleTranslationEndpoint, { cache: "no-store" }).then((response) => {
    modelStatus.textContent = response.ok ? "Local Hy-MT3 translator ready." : "Local Hy-MT3 translator unavailable.";
  }).catch(() => { modelStatus.textContent = "Local Hy-MT3 translator unavailable."; });

  box.querySelector(".pref-actions").before(group);
  const playback = document.createElement("div");
  playback.className = "settings-group";
  playback.innerHTML = "<h4>Playback</h4>";
  const next = checkbox(localStorage.getItem("miwayomi.autoPlayNext") !== "off", (checked) => {
    setAutoPlay(checked);
    const playerControl = document.getElementById("autoPlayCb");
    if (playerControl) playerControl.checked = checked;
  });
  const source = checkbox(localStorage.getItem("miwayomi.autoSource") !== "off", (checked) => {
    setAutoSource(checked);
    const playerControl = document.getElementById("autoSrcCb");
    if (playerControl) playerControl.checked = checked;
  });
  addSetting(playback, "Autoplay next episode", "", next);
  addSetting(playback, "Automatically choose a stream", "", source);
  group.after(playback);
}

function translateSubtitleTrack(video, original, preset, englishWhileWaiting, status) {
  if (!original.cues?.length || typeof VTTCue === "undefined") {
    original.mode = "showing";
    status.textContent = "These subtitles could not be translated.";
    return () => {};
  }

  let track = translatedSubtitleTracks.get(video);
  if (!track) {
    track = video.addTextTrack("subtitles", "Danish (translated)", "da");
    translatedSubtitleTracks.set(video, track);
  }
  track.mode = "showing";
  const copies = Array.from(original.cues, (cue) => {
    const copy = new VTTCue(cue.startTime, cue.endTime, englishWhileWaiting ? cue.text : "");
    for (const property of ["vertical", "line", "snapToLines", "lineAlign", "position", "positionAlign", "size", "align"]) {
      if (cue[property] !== undefined) copy[property] = cue[property];
    }
    if (cue.region) copy.region = cue.region;
    track.addCue(copy);
    return { original: cue, copy, text: cue.getCueAsHTML().textContent.trim(), finished: false };
  });
  const cues = copies.filter((cue) => cue.text && cue.text.length <= 450);
  for (const cue of copies) {
    if (!cue.text || cue.text.length > 450) cue.copy.text = cue.original.text;
  }
  if (!cues.length) {
    for (const cue of copies) track.removeCue(cue.copy);
    track.mode = "disabled";
    original.mode = "showing";
    status.textContent = "These subtitles could not be translated.";
    return () => {};
  }

  const abort = new AbortController();
  const groups = [];
  for (let start = 0; start < cues.length;) {
    const end = Math.min(start + (start === 0 ? 4 : 8), cues.length);
    groups.push({ start, end, done: false });
    start = end;
  }
  let timer;
  let working = false;
  let unavailable = false;
  let translatedAny = false;
  status.textContent = "Preparing Danish subtitles…";

  function showOriginalWhileWaiting(show) {
    for (const cue of cues) {
      if (!cue.finished) cue.copy.text = show ? cue.original.text : "";
    }
  }

  async function translateAhead() {
    if (working || timer || abort.signal.aborted) return;
    const now = video.currentTime;
    const group = groups.find(({ start, end, done }) => !done && cues[start].copy.startTime <= now + 100
      && cues.slice(start, end).some((cue) => cue.copy.endTime >= now));
    if (!group) return;
    const { start, end } = group;
    const texts = (first, last) => cues.slice(first, last).map((cue) => cue.text);
    working = true;
    let retryAfter = 0;
    try {
      const response = await fetch(subtitleTranslationEndpoint, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        signal: abort.signal,
        body: JSON.stringify({
          preset,
          before: texts(Math.max(start - 3, 0), start),
          cues: texts(start, end),
          after: texts(end, end + 3),
        }),
      });
      if (response.status === 429) {
        retryAfter = 1500;
        return;
      }
      if (!response.ok) throw new Error("Local translator unavailable");
      const result = await response.json();
      if (abort.signal.aborted) return;
      if (!Array.isArray(result.cues) || result.cues.length !== end - start) {
        throw new Error("Invalid translation response");
      }
      if (unavailable) showOriginalWhileWaiting(englishWhileWaiting);
      unavailable = false;
      for (let index = start; index < end; index++) {
        const cue = cues[index];
        const translation = result.cues[index - start];
        if (typeof translation === "string" && translation.trim()) {
          cue.copy.text = translation.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
          translatedAny = true;
        } else {
          cue.copy.text = cue.original.text;
        }
        cue.finished = true;
      }
      group.done = true;
      status.textContent = translatedAny ? "Danish subtitles available." : "This batch is using English subtitles.";
    } catch {
      if (abort.signal.aborted) return;
      unavailable = true;
      showOriginalWhileWaiting(true);
      status.textContent = "Local translator unavailable. Showing English where needed.";
      retryAfter = 10000;
    } finally {
      working = false;
      if (!abort.signal.aborted) {
        timer = setTimeout(() => {
          timer = undefined;
          translateAhead();
        }, retryAfter);
      }
    }
  }

  video.addEventListener("timeupdate", translateAhead);
  video.addEventListener("seeking", translateAhead);
  translateAhead();
  return () => {
    abort.abort();
    clearTimeout(timer);
    video.removeEventListener("timeupdate", translateAhead);
    video.removeEventListener("seeking", translateAhead);
    for (const cue of copies) track.removeCue(cue.copy);
    track.mode = "disabled";
  };
}
