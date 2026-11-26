// Loaded with Miwayomi's browser player. The media element renders timed cues.
let disposeSourceSubtitles = () => {};

function showSourceSubtitles(video, sourceTracks, sourceId, headers, videoUrl) {
  disposeSourceSubtitles();
  const controls = video.parentElement.querySelector(".player-controls");
  if (!controls) return;

  const tracks = [];
  const seen = new Set();
  for (const sourceTrack of sourceTracks ?? []) {
    if (!sourceTrack?.url) continue;
    let url;
    try { url = new URL(sourceTrack.url, videoUrl); } catch { continue; }
    if (!['http:', 'https:'].includes(url.protocol) || seen.has(url.href)) continue;
    seen.add(url.href);
    tracks.push({ url, label: sourceTrack.lang?.trim() || `Track ${tracks.length + 1}` });
  }
  if (!tracks.length) return;

  const row = document.createElement("label");
  row.className = "pctl";
  const select = document.createElement("select");
  const status = document.createElement("span");
  status.setAttribute("role", "status");
  select.append(new Option("Off", "off"));
  tracks.forEach((track, index) => select.append(new Option(track.label, String(index))));
  row.append("Subtitles ", select, status);
  controls.append(row);

  let request;
  let element;
  let objectUrl;

  function clearTrack() {
    request?.abort();
    if (element) {
      element.track.mode = "disabled";
      element.remove();
    }
    if (objectUrl) URL.revokeObjectURL(objectUrl);
    element = undefined;
    objectUrl = undefined;
  }

  function showFailure() {
    clearTrack();
    select.value = "off";
    status.textContent = "Could not load this track.";
  }

  async function changeTrack() {
    clearTrack();
    const selected = tracks[select.value];
    status.textContent = "";
    if (!selected) return;

    request = new AbortController();
    const { signal } = request;
    const params = new URLSearchParams({ sourceId, url: selected.url.href, headers });
    status.textContent = "Loading…";
    try {
      const response = await fetch(`/api/v1/proxy?${params}`, { signal });
      if (!response.ok) throw new Error(`Subtitle request returned ${response.status}`);
      const captions = subtitlesAsWebVtt(await response.text());
      if (signal.aborted) return;

      objectUrl = URL.createObjectURL(new Blob([captions], { type: "text/vtt" }));
      element = document.createElement("track");
      element.kind = "subtitles";
      element.label = selected.label;
      element.srclang = /^[a-z]{2,3}(-[a-z0-9]{2,8})*$/i.test(selected.label) ? selected.label : "und";
      element.src = objectUrl;
      element.addEventListener("load", () => {
        if (!signal.aborted) status.textContent = "";
      }, { once: true });
      element.addEventListener("error", () => {
        if (!signal.aborted) showFailure();
      }, { once: true });
      // Use a single caption track at a time when this stream also has embedded subtitles.
      for (const track of video.textTracks) {
        if (track.kind === "subtitles" || track.kind === "captions") track.mode = "disabled";
      }
      video.append(element);
      element.track.mode = "showing";
    } catch {
      if (!signal.aborted) showFailure();
    }
  }

  select.addEventListener("change", changeTrack);
  const observer = new MutationObserver(() => {
    if (!video.isConnected) disposeSourceSubtitles();
  });
  observer.observe(document.getElementById("content"), { childList: true, subtree: true });
  disposeSourceSubtitles = () => {
    observer.disconnect();
    clearTrack();
    row.remove();
  };
}

function subtitlesAsWebVtt(file) {
  const text = file.replace(/^\uFEFF/, "").replace(/\r\n?/g, "\n");
  if (/^WEBVTT(?:[ \t]|$)/m.test(text.split("\n", 1)[0])) return text;

  const cues = [];
  if (/^\[Events\][ \t]*$/mi.test(text)) {
    let inEvents = false;
    let columns = [];
    for (const line of text.split("\n")) {
      const field = line.trim();
      if (field.startsWith("[")) {
        inEvents = field.toLowerCase() === "[events]";
        continue;
      }
      if (!inEvents) continue;
      if (/^Format:/i.test(field)) {
        columns = field.slice(7).split(",").map((name) => name.trim().toLowerCase());
        continue;
      }
      if (!/^Dialogue:/i.test(field)) continue;
      const start = columns.indexOf("start");
      const end = columns.indexOf("end");
      if (start < 0 || end < 0 || columns.at(-1) !== "text") continue;
      const values = [];
      let remaining = field.slice(9);
      for (let index = 1; index < columns.length; index++) {
        const comma = remaining.indexOf(",");
        if (comma < 0) break;
        values.push(remaining.slice(0, comma));
        remaining = remaining.slice(comma + 1);
      }
      if (values.length !== columns.length - 1 || /\\p[1-9]\d*\b/.test(remaining)) continue;
      const plain = remaining.replace(/\{\\[^}]*\}/g, "").replace(/\\[Nn]/g, "\n").replace(/\\h/g, "\u00a0");
      const escaped = plain.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
      addSubtitleCue(cues, values[start], values[end], escaped);
    }
  } else {
    for (const block of text.split(/\n[ \t]*\n/)) {
      const lines = block.trim().split("\n");
      const index = lines.findIndex((line) => line.includes("-->"));
      if (index < 0 || index > 1) continue;
      const [start, end] = lines[index].split(/\s*-->\s*/);
      addSubtitleCue(cues, start, end.split(/\s+/, 1)[0], lines.slice(index + 1).join("\n"));
    }
  }
  if (!cues.length) throw new Error("No supported subtitle cues");
  cues.sort((first, second) => first.start - second.start);
  return "WEBVTT\n\n" + cues.map(({ start, end, caption }) =>
    `${formatSubtitleTime(start)} --> ${formatSubtitleTime(end)}\n${caption}\n`).join("\n");
}

function addSubtitleCue(cues, start, end, caption) {
  const startTime = subtitleMilliseconds(start);
  const endTime = subtitleMilliseconds(end);
  const text = caption.trim();
  if (text && startTime !== null && endTime !== null && endTime > startTime) {
    cues.push({ start: startTime, end: endTime, caption: text });
  }
}

function subtitleMilliseconds(value) {
  const match = /^(?:(\d+):)?([0-5]?\d):([0-5]\d)[.,](\d{1,3})$/.exec(value.trim());
  if (!match) return null;
  const [, hours = "0", minutes, seconds, fraction] = match;
  const result = ((Number(hours) * 60 + Number(minutes)) * 60 + Number(seconds)) * 1000 + Number(fraction.padEnd(3, "0"));
  return Number.isSafeInteger(result) ? result : null;
}

function formatSubtitleTime(time) {
  const hours = Math.floor(time / 3600000);
  const minutes = Math.floor(time / 60000) % 60;
  const seconds = Math.floor(time / 1000) % 60;
  const millis = time % 1000;
  return [hours, minutes, seconds].map((unit) => String(unit).padStart(2, "0")).join(":") + "." + String(millis).padStart(3, "0");
}
