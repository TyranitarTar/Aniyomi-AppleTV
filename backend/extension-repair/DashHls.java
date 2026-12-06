package appletv.backend;

import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpServer;
import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.net.InetSocketAddress;
import java.net.URI;
import java.net.URLDecoder;
import java.net.URLEncoder;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.Executors;
import java.util.regex.Pattern;
import javax.xml.XMLConstants;
import javax.xml.parsers.DocumentBuilderFactory;
import org.w3c.dom.Element;

final class DashHls {
    private static final String ROUTE = "/api/v1/dash-hls/";
    private static final String MIWAYOMI = "http://127.0.0.1:4567";
    private static final int MAX_SEGMENTS = 8192;
    private static final int MAX_MANIFEST_BYTES = 1024 * 1024;
    private static final long CACHE_LIFETIME_NANOS = Duration.ofMinutes(2).toNanos();
    private static final Pattern TEMPLATE = Pattern.compile("\\$\\$|\\$(RepresentationID|Bandwidth|Number|Time)(?:%0([1-9])d)?\\$");
    private static final Pattern BYTE_RANGE = Pattern.compile("bytes (\\d+)-(\\d+)/(\\d+|\\*)");
    private final HttpClient client = HttpClient.newBuilder().connectTimeout(Duration.ofSeconds(5)).build();
    private final Map<String, CachedManifest> cache = new LinkedHashMap<>(16, 0.75f, true);

    static void start() throws IOException {
        var bridge = new DashHls();
        var server = HttpServer.create(new InetSocketAddress("0.0.0.0", 4568), 0);
        server.setExecutor(Executors.newVirtualThreadPerTaskExecutor());
        server.createContext(ROUTE, bridge::respond);
        server.createContext("/api/v1/media/", bridge::relayMedia);
        SubtitleTranslation.register(server);
        server.start();
    }

    private void relayMedia(HttpExchange exchange) throws IOException {
        try (exchange) {
            boolean head = "HEAD".equals(exchange.getRequestMethod());
            if (!head && !"GET".equals(exchange.getRequestMethod())) {
                send(exchange, 405, "text/plain; charset=utf-8", "Playback requires GET or HEAD.");
                return;
            }
            var query = readQuery(exchange.getRequestURI().getRawQuery());
            URI target;
            try {
                var url = remoteUri(query.getOrDefault("url", ""));
                target = URI.create(MIWAYOMI + "/api/v1/proxy?url=" + encode(url.toString())
                    + "&sourceId=" + encode(query.getOrDefault("sourceId", ""))
                    + "&headers=" + encode(query.getOrDefault("headers", "")));
            } catch (IllegalArgumentException invalid) {
                send(exchange, 400, "text/plain; charset=utf-8", "Invalid media URL.");
                return;
            }

            String requested = exchange.getRequestHeaders().getFirst("Range");
            var request = HttpRequest.newBuilder(target).timeout(Duration.ofSeconds(20))
                .header("Range", head ? "bytes=0-0" : requested == null ? "bytes=0-" : requested).build();
            HttpResponse<java.io.InputStream> response;
            try {
                response = client.send(request, HttpResponse.BodyHandlers.ofInputStream());
            } catch (InterruptedException interrupted) {
                Thread.currentThread().interrupt();
                return;
            } catch (IOException failed) {
                send(exchange, 502, "text/plain; charset=utf-8", "The media source did not respond.");
                return;
            }

            try (var bytes = response.body()) {
                int status = response.statusCode();
                var output = exchange.getResponseHeaders();
                var range = BYTE_RANGE.matcher(response.headers().firstValue("Content-Range").orElse(""));
                boolean partial = status == 206 && range.matches();
                long start = partial ? Long.parseLong(range.group(1)) : 0;
                long end = partial ? Long.parseLong(range.group(2)) : -1;
                long total = partial && !"*".equals(range.group(3)) ? Long.parseLong(range.group(3)) : -1;
                long length = partial ? end - start + 1 : response.headers().firstValueAsLong("Content-Length").orElse(-1);
                boolean fullResponse = partial && (head || requested == null && start == 0 && end + 1 == total);

                response.headers().firstValue("Content-Type").ifPresent(value -> output.set("Content-Type", value));
                if (partial) output.set("Accept-Ranges", "bytes");
                if (partial && !fullResponse) output.set("Content-Range", range.group());
                if (head) {
                    long size = partial ? total : length;
                    if (size >= 0) output.set("Content-Length", Long.toString(size));
                    exchange.sendResponseHeaders(fullResponse ? 200 : status, -1);
                } else if (length == 0) {
                    output.set("Content-Length", "0");
                    exchange.sendResponseHeaders(status, -1);
                } else {
                    exchange.sendResponseHeaders(fullResponse ? 200 : status, Math.max(0, length));
                    bytes.transferTo(exchange.getResponseBody());
                }
            }
        }
    }

    private void respond(HttpExchange exchange) throws IOException {
        try (exchange) {
            if (!"GET".equals(exchange.getRequestMethod()) && !"HEAD".equals(exchange.getRequestMethod())) {
                send(exchange, 405, "text/plain; charset=utf-8", "Playback requires GET or HEAD.");
                return;
            }
            String path = exchange.getRequestURI().getPath();
            if (!path.equals(ROUTE + "master.m3u8") && !path.equals(ROUTE + "track.m3u8")) {
                send(exchange, 404, "text/plain; charset=utf-8", "Playlist not found.");
                return;
            }
            try {
                var query = readQuery(exchange.getRequestURI().getRawQuery());
                var upstream = remoteUri(query.getOrDefault("url", ""));
                String options = "sourceId=" + encode(query.getOrDefault("sourceId", ""))
                    + "&headers=" + encode(query.getOrDefault("headers", ""));
                String identity = "url=" + encode(upstream.toString()) + "&" + options;
                var manifest = manifest(upstream, identity);
                String playlist = path.endsWith("master.m3u8") ? manifest.master(identity)
                    : manifest.tracks.get(Integer.parseInt(query.getOrDefault("track", "-1"))).playlist(options);
                send(exchange, 200, "application/vnd.apple.mpegurl", playlist);
            } catch (IllegalArgumentException | IndexOutOfBoundsException invalid) {
                send(exchange, 422, "text/plain; charset=utf-8", "This DASH stream cannot be played with the current HLS bridge.");
            } catch (Exception failed) {
                System.err.println("[dash playback] " + failed.getClass().getSimpleName());
                send(exchange, 502, "text/plain; charset=utf-8", "Could not load the source playlist.");
            }
        }
    }

    private Manifest manifest(URI upstream, String identity) throws Exception {
        synchronized (cache) {
            var current = cache.get(identity);
            if (current != null && System.nanoTime() - current.loadedAt < CACHE_LIFETIME_NANOS) return current.manifest;
        }
        var request = HttpRequest.newBuilder(URI.create(MIWAYOMI + "/api/v1/proxy?" + identity))
            .timeout(Duration.ofSeconds(12)).build();
        var response = client.send(request, HttpResponse.BodyHandlers.ofInputStream());
        Manifest parsed;
        try (var body = response.body()) {
            if (response.statusCode() != 200) throw new IOException("DASH upstream response");
            var xml = body.readNBytes(MAX_MANIFEST_BYTES + 1);
            if (xml.length > MAX_MANIFEST_BYTES) throw new IOException("DASH manifest too large");
            parsed = parse(xml, upstream);
        }
        synchronized (cache) {
            cache.put(identity, new CachedManifest(parsed, System.nanoTime()));
            if (cache.size() > 24) cache.remove(cache.keySet().iterator().next());
        }
        return parsed;
    }

    static Manifest parse(byte[] xml, URI uri) throws Exception {
        var factory = DocumentBuilderFactory.newInstance();
        factory.setNamespaceAware(true);
        factory.setFeature("http://apache.org/xml/features/disallow-doctype-decl", true);
        factory.setAttribute(XMLConstants.ACCESS_EXTERNAL_DTD, "");
        factory.setAttribute(XMLConstants.ACCESS_EXTERNAL_SCHEMA, "");
        var root = factory.newDocumentBuilder().parse(new ByteArrayInputStream(xml)).getDocumentElement();
        var periods = children(root, "Period");
        if (!"MPD".equals(root.getLocalName()) || "dynamic".equals(root.getAttribute("type"))
            || periods.size() != 1 || root.getElementsByTagNameNS("*", "ContentProtection").getLength() != 0) {
            throw new IllegalArgumentException("Unsupported DASH presentation");
        }
        var period = periods.getFirst();
        String duration = value("", "duration", period);
        if (duration.isEmpty()) duration = root.getAttribute("mediaPresentationDuration");
        Duration length = duration.isEmpty() ? Duration.ZERO : Duration.parse(duration);
        var tracks = new ArrayList<Track>();
        for (var adaptation : children(period, "AdaptationSet")) {
            for (var representation : children(adaptation, "Representation")) {
                String codec = value("", "codecs", representation, adaptation);
                boolean video = codec.startsWith("avc1.") || codec.startsWith("avc3.");
                if (!video && !codec.startsWith("mp4a.")) continue;
                URI base = uri;
                for (var level : List.of(root, period, adaptation, representation)) {
                    var baseNode = child(level, "BaseURL");
                    if (baseNode != null) base = base.resolve(baseNode.getTextContent().trim());
                }
                var tiers = new Element[] { child(representation, "SegmentTemplate"), child(adaptation, "SegmentTemplate"), child(period, "SegmentTemplate") };
                var pattern = value("", "media", tiers);
                var initializer = value("", "initialization", tiers);
                if (pattern.isEmpty() || initializer.isEmpty()) continue;
                long scale = Long.parseLong(value("1", "timescale", tiers));
                long initialNumber = Long.parseLong(value("1", "startNumber", tiers));
                long bitrate = Long.parseLong(value("0", "bandwidth", representation));
                if (scale <= 0 || initialNumber < 0 || bitrate <= 0) continue;
                long offset = Long.parseLong(value("0", "presentationTimeOffset", tiers));
                long end = Math.addExact(offset, Math.round((length.toSeconds() + length.getNano() / 1e9) * scale));
                var span = timeline(tiers);
                var segments = new ArrayList<Segment>();
                String id = representation.getAttribute("id");
                long time = 0;
                if (span == null) {
                    long ticks = Long.parseLong(value("0", "duration", tiers));
                    addSegments(segments, base, pattern, id, bitrate, initialNumber, 0, ticks, end, scale);
                } else {
                    var entries = children(span, "S");
                    for (int i = 0; i < entries.size(); i++) {
                        var entry = entries.get(i);
                        long ticks = Long.parseLong(entry.getAttribute("d"));
                        time = Long.parseLong(value(Long.toString(time), "t", entry));
                        long repeat = Long.parseLong(value("0", "r", entry));
                        if (ticks <= 0 || repeat < -1) throw new IllegalArgumentException("Invalid DASH timeline");
                        long until = repeat < 0 ? end : Math.addExact(time, Math.multiplyExact(repeat + 1, ticks));
                        if (repeat < 0 && i + 1 < entries.size()) {
                            until = Long.parseLong(value(Long.toString(until), "t", entries.get(i + 1)));
                        }
                        time = addSegments(segments, base, pattern, id, bitrate, initialNumber, time, ticks, until, scale);
                    }
                }
                if (segments.isEmpty()) continue;
                URI initialization = remoteUri(base.resolve(expand(initializer, id, bitrate, initialNumber, 0)).toString());
                tracks.add(new Track(video, codec, bitrate, value("", "width", representation, adaptation),
                    value("", "height", representation, adaptation), value("und", "lang", adaptation), initialization, segments));
            }
        }
        if (tracks.stream().noneMatch(Track::video)) throw new IllegalArgumentException("No supported video track");
        return new Manifest(List.copyOf(tracks));
    }

    private static long addSegments(List<Segment> segments, URI base, String pattern, String id, long bandwidth,
                                    long firstNumber, long time, long ticks, long end, long scale) {
        if (ticks <= 0) throw new IllegalArgumentException("Invalid segment duration");
        while (time < end) {
            if (segments.size() >= MAX_SEGMENTS) throw new IllegalArgumentException("Too many DASH segments");
            URI segment = base.resolve(expand(pattern, id, bandwidth, firstNumber + segments.size(), time));
            segments.add(new Segment(remoteUri(segment.toString()), (double) Math.min(ticks, end - time) / scale));
            time = Math.addExact(time, ticks);
        }
        return time;
    }

    private static String expand(String pattern, String id, long bandwidth, long number, long time) {
        return TEMPLATE.matcher(pattern).replaceAll(match -> {
            String field = match.group(1);
            if (field == null) return "\\$";
            if (field.equals("RepresentationID")) return java.util.regex.Matcher.quoteReplacement(id);
            long value = switch (field) { case "Number" -> number; case "Bandwidth" -> bandwidth; default -> time; };
            return match.group(2) == null ? Long.toString(value) : String.format(Locale.ROOT, "%0" + match.group(2) + "d", value);
        });
    }

    private static Element timeline(Element[] templates) {
        for (var template : templates) {
            var node = child(template, "SegmentTimeline");
            if (node != null) return node;
        }
        return null;
    }

    private static String value(String fallback, String attribute, Element... levels) {
        for (var level : levels) if (level != null && level.hasAttribute(attribute)) return level.getAttribute(attribute);
        return fallback;
    }

    private static Element child(Element parent, String name) {
        var found = children(parent, name);
        return found.isEmpty() ? null : found.getFirst();
    }

    private static List<Element> children(Element parent, String name) {
        var matching = new ArrayList<Element>();
        if (parent != null) {
            for (var node = parent.getFirstChild(); node != null; node = node.getNextSibling()) {
                if (node instanceof Element element && name.equals(element.getLocalName())) matching.add(element);
            }
        }
        return matching;
    }

    private static URI remoteUri(String value) {
        var uri = URI.create(value);
        if (uri.getHost() == null || uri.getUserInfo() != null
            || !("https".equalsIgnoreCase(uri.getScheme()) || "http".equalsIgnoreCase(uri.getScheme()))) {
            throw new IllegalArgumentException("Invalid media URL");
        }
        return uri;
    }

    private static Map<String, String> readQuery(String query) {
        var fields = new LinkedHashMap<String, String>();
        if (query != null) {
            for (String item : query.split("&")) {
                int eq = item.indexOf('=');
                if (eq > 0) fields.put(item.substring(0, eq), URLDecoder.decode(item.substring(eq + 1), StandardCharsets.UTF_8));
            }
        }
        return fields;
    }

    private static String encode(String text) { return URLEncoder.encode(text, StandardCharsets.UTF_8); }

    private static void send(HttpExchange exchange, int status, String type, String text) throws IOException {
        byte[] bytes = text.getBytes(StandardCharsets.UTF_8);
        boolean head = "HEAD".equals(exchange.getRequestMethod());
        exchange.getResponseHeaders().set("Content-Type", type);
        exchange.getResponseHeaders().set("Content-Length", Integer.toString(bytes.length));
        exchange.sendResponseHeaders(status, head ? -1 : bytes.length);
        if (!head) exchange.getResponseBody().write(bytes);
    }

    private static String quote(String text) { return text.replaceAll("[^a-zA-Z0-9_.-]", "_"); }

    record Manifest(List<Track> tracks) {
        String master(String identity) {
            var result = new StringBuilder("#EXTM3U\n#EXT-X-VERSION:7\n");
            Track sound = tracks.stream().filter(track -> !track.video).findFirst().orElse(null);
            if (sound != null) {
                int index = tracks.indexOf(sound);
                result.append("#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"audio\",NAME=\"Audio\",LANGUAGE=\"")
                    .append(quote(sound.language)).append("\",DEFAULT=YES,AUTOSELECT=YES,URI=\"")
                    .append(ROUTE).append("track.m3u8?").append(identity).append("&track=").append(index).append("\"\n");
            }
            for (int i = 0; i < tracks.size(); i++) {
                var track = tracks.get(i);
                if (!track.video) continue;
                result.append("#EXT-X-STREAM-INF:BANDWIDTH=").append(track.bitrate + (sound == null ? 0 : sound.bitrate));
                result.append(",CODECS=\"").append(quote(track.codec));
                if (sound != null) result.append(',').append(quote(sound.codec));
                result.append('"');
                if (track.width.matches("[1-9]\\d*") && track.height.matches("[1-9]\\d*")) {
                    result.append(",RESOLUTION=").append(track.width).append('x').append(track.height);
                }
                if (sound != null) result.append(",AUDIO=\"audio\"");
                result.append('\n').append(ROUTE).append("track.m3u8?").append(identity).append("&track=").append(i).append('\n');
            }
            return result.toString();
        }
    }

    record Track(boolean video, String codec, long bitrate, String width, String height, String language,
                 URI initialization, List<Segment> segments) {
        String playlist(String options) {
            int longest = (int) Math.ceil(segments.stream().mapToDouble(Segment::duration).max().orElseThrow());
            var result = new StringBuilder("#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-MEDIA-SEQUENCE:0\n");
            result.append("#EXT-X-TARGETDURATION:").append(longest).append('\n');
            result.append("#EXT-X-MAP:URI=\"").append(media(initialization, options)).append("\"\n");
            for (var segment : segments) {
                result.append(String.format(Locale.ROOT, "#EXTINF:%.6f,\n", segment.duration));
                result.append(media(segment.uri, options)).append('\n');
            }
            return result.append("#EXT-X-ENDLIST\n").toString();
        }

        private static String media(URI uri, String options) {
            return "/api/v1/media/fragment.m4s?url=" + encode(uri.toString()) + "&" + options;
        }
    }

    record Segment(URI uri, double duration) {}
    private record CachedManifest(Manifest manifest, long loadedAt) {}
}
