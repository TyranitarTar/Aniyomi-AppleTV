package animetv.extensions

import android.os.SystemClock
import android.util.Base64
import android.util.LruCache
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import eu.kanade.tachiyomi.animesource.model.AnimeFilterList
import eu.kanade.tachiyomi.animesource.model.AnimesPage
import eu.kanade.tachiyomi.animesource.model.SAnime
import eu.kanade.tachiyomi.animesource.model.SEpisode
import eu.kanade.tachiyomi.animesource.model.Track
import eu.kanade.tachiyomi.animesource.model.Video
import okhttp3.HttpUrl
import okhttp3.Response
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import org.jsoup.Jsoup
import org.jsoup.nodes.Document
import java.io.IOException
import java.security.GeneralSecurityException
import java.util.concurrent.TimeUnit
import javax.crypto.Cipher
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec

class AnimeKai : AnimeTvSource() {
    // Keep existing Aniyomi library entries linked across display name changes.
    override val id: Long = 7714584944046187504L
    override val name = "AnimeKai (Mizuyomi)"
    override val lang = "en"
    override val baseUrl = "https://animekaitv.to"

    private data class ServerIds(val expires: Long, val byNumber: Map<String, String>)
    private val episodes = LruCache<String, ServerIds>(8)
    private val requests = Semaphore(4)

    // Preserve site ordering even when a later mirror finishes first.
    private fun <T, R> parallel(items: List<T>, work: (T) -> R): List<R> = runBlocking {
        items.map { item -> async(Dispatchers.IO) { requests.withPermit { work(item) } } }.awaitAll()
    }

    override fun popularAnimeRequest(page: Int) = request(endpoint("/most-viewed/", "page" to page.toString()))

    override fun latestUpdatesRequest(page: Int) = request(endpoint("/latest-updated/", "page" to page.toString()))

    override fun searchAnimeRequest(page: Int, query: String, filters: AnimeFilterList) =
        request(endpoint("/filter", "keyword" to query, "page" to page.toString()))

    override fun popularAnimeParse(response: Response) = listing(response)

    override fun latestUpdatesParse(response: Response) = listing(response)

    override fun searchAnimeParse(response: Response) = listing(response)

    private fun listing(response: Response): AnimesPage {
        val page = response.request.url
        val doc = response.document()
        val results = doc.select("div.ani.items > div.item").mapNotNull { item ->
            val link = item.selectFirst("a.name") ?: return@mapNotNull null
            val url = localUrl(link.attr("href"), page) ?: return@mapNotNull null
            val slug = url.pathSegments.getOrNull(1)?.takeIf(String::isNotBlank) ?: return@mapNotNull null
            if (url.pathSegments.first() != "watch" || link.text().isBlank()) return@mapNotNull null
            val series = root.newBuilder().addPathSegments("watch").addPathSegment(slug).build()
            card(link.text(), series, item.selectFirst(".poster img, img"), page)
        }.distinctBy { it.url }
        return AnimesPage(results, doc.selectFirst("a[rel=next], nav ul.pagination li.active ~ li a") != null)
    }

    override fun animeDetailsParse(response: Response): SAnime = details(response, "div.desc, .anime-synopsis, #synopsis")

    override fun episodeListParse(response: Response): List<SEpisode> {
        val page = response.request.url
        return episodeLinks(response.document(), page).keys.mapNotNull { number ->
            val ordinal = number.toFloatOrNull()?.takeIf(Float::isFinite) ?: return@mapNotNull null
            val path = episodeUrl(page, number).encodedPath
            episode("Episode $number", ordinal, path)
        }.distinctBy { it.url }.sortedByDescending { it.episode_number }
    }

    private fun episodeLinks(doc: Document, page: HttpUrl): Map<String, String> {
        val item = doc.selectFirst("#watch-main[data-id]") ?: doc.selectFirst("[data-id], [data-tip]")
        val id = item?.attr("data-id")?.ifBlank { item.attr("data-tip") }
            ?.takeIf { identifier.matches(it) } ?: throw IOException("AnimeKai episode list is unavailable")
        val url = root.newBuilder().addPathSegments("ajax/episode/list").addPathSegment(id)
            .addQueryParameter("vrf", KaiQuery.encode(id)).build()
        val result = json(url, page).getString("result")
        return Jsoup.parseBodyFragment(result).select("a[data-num][data-ids]")
            .toList().filter { it.attr("data-ids").isNotBlank() }
            .associate { it.attr("data-num") to it.attr("data-ids") }
            .also { episodes.put(page.encodedPath.trimEnd('/'), ServerIds(SystemClock.elapsedRealtime() + 300_000, it)) }
    }

    private fun episodeUrl(series: HttpUrl, number: String): HttpUrl =
        series.newBuilder().encodedPath(series.encodedPath.trimEnd('/')).query(null)
            .addPathSegment("ep-$number").build()

    override fun videos(episode: SEpisode): List<Video> {
        val page = localUrl(episode.url) ?: throw IOException("Invalid AnimeKai episode URL")
        val series = localUrl(page.encodedPath.substringBeforeLast('/')) ?: throw IOException("Invalid series URL")
        val number = page.pathSegments.last().removePrefix("ep-")
        val cached = episodes[series.encodedPath]?.takeIf { it.expires > SystemClock.elapsedRealtime() }
            ?.byNumber?.get(number)
        if (cached != null) {
            val streams = mirror { resolveServers(page, cached) }
            if (streams.isNotEmpty()) return streams
        }
        val servers = episodeLinks(document(series), series)[number]
            ?: throw IOException("AnimeKai episode is unavailable")
        return resolveServers(page, servers)
    }

    private fun resolveServers(page: HttpUrl, servers: String): List<Video> {
        val result = json(endpoint("/ajax/server/list", "servers" to servers), page).getString("result")
        val nodes = Jsoup.parseBodyFragment(result).select("[data-link-id]:not(.download-icon)")
            .toList().filter { it.attr("data-link-id").isNotBlank() }.distinctBy { it.attr("data-link-id") }.take(8)
        val streams = parallel(nodes) { server ->
            mirror {
                val id = server.attr("data-link-id")
                val embed = json(endpoint("/ajax/server", "get" to id), page, 5)
                    .getJSONObject("result").getString("url")
                val url = resolve(embed, page) ?: return@mirror emptyList()
                val edition = server.closest("[data-type]")?.attr("data-type").orEmpty().uppercase()
                val label = "$edition ${server.text().ifBlank { url.host }}".trim()
                if (playable(url)) listOf(video(url, label, page)) else playerVideos(url, page, label)
            }
        }.flatten().sortedBy { video ->
            when {
                video.quality.startsWith("DUB ") -> 3
                video.subtitleTracks.any { english.matches(it.lang) } -> 0
                video.subtitleTracks.isNotEmpty() -> 1
                else -> 2
            }
        }.distinctBy { it.videoUrl }
        val englishTracks = streams.mapNotNull { stream ->
            stream.subtitleTracks.firstOrNull { english.matches(it.lang) }?.let { it to stream }
        }.distinctBy { it.first.url }
        val captions = parallel(englishTracks) { (track, stream) ->
            track.url to inlineEnglish(track, stream)
        }.toMap()
        return streams.map { stream ->
            val tracks = stream.subtitleTracks
            val en = tracks.firstOrNull { english.matches(it.lang) } ?: return@map stream
            val inline = captions[en.url] ?: return@map stream
            Video(stream.url, stream.quality, stream.videoUrl, headers = stream.headers,
                subtitleTracks = listOf(inline, Track(en.url, "English (remote)")) + (tracks - en))
        }
    }

    // mpv can read memory:// directly. Keep the HTTPS track for other players and failed fetches.
    private fun inlineEnglish(track: Track, stream: Video): Track? {
        val url = resolve(track.url) ?: return null
        if (!url.encodedPath.endsWith(".vtt", true)) return null
        val call = client.newCall(request(url, stream.headers ?: headers))
        call.timeout().timeout(3, TimeUnit.SECONDS)
        return try {
            call.execute().use { response ->
                if (!response.isSuccessful) return null
                val source = response.body.source()
                if (source.request(128 * 1024L + 1)) return null
                val text = source.readUtf8().removePrefix("\uFEFF")
                if (!text.startsWith("WEBVTT") || "-->" !in text || '\u0000' in text) return null
                Track("memory://$text", "English")
            }
        } catch (_: IOException) {
            null
        }
    }

    private fun playerVideos(url: HttpUrl, referer: HttpUrl, label: String): List<Video> {
        val doc = document(url, referer, timeoutSeconds = 5)
        val page = resolve(doc.location(), url) ?: return emptyList()
        val direct = directVideos(doc, page, label)
        if ("/stream/" !in page.encodedPath) return direct
        return mirror { streamVideos(doc, page, label, direct) }.ifEmpty { direct }
    }

    private fun streamVideos(doc: Document, page: HttpUrl, label: String, direct: List<Video>): List<Video> {
        val id = doc.selectFirst("[data-id]")?.attr("data-id")?.takeIf(String::isNotBlank)
            ?: playerTitle.find(doc.title())?.groupValues?.get(1)
            ?: playerId.find(doc.scripts())?.groupValues?.get(1) ?: return emptyList()
        val source = page.newBuilder().encodedPath("/stream/getSources").query(null)
            .addQueryParameter("id", id).addQueryParameter("st", "other").apply {
                page.queryParameter("s")?.let { addQueryParameter("s", it) }
            }.build()
        val payload = json(source, page, 5)
        val addresses = when (val sources = payload.opt("sources")) {
            is String -> listOf(sources)
            is JSONArray -> (0 until sources.length()).mapNotNull { sources.optJSONObject(it)?.optString("file") }
            else -> emptyList()
        }
        val directUrls = addresses.mapNotNull { resolve(it, page) }.filter(::playable)
        val urls = directUrls.ifEmpty {
            val file = KaiEnvelope.playlist(payload.optString("enc")) ?: return@ifEmpty emptyList()
            listOfNotNull(resolve(file, page)?.takeIf(::playable))
        }
        val tracks = payload.optJSONArray("tracks")?.let { entries ->
            (0 until entries.length()).mapNotNull { index ->
                val track = entries.optJSONObject(index) ?: return@mapNotNull null
                val title = track.optString("label").ifBlank { track.optString("srclang") }.trim()
                val file = resolve(track.optString("file"), page)
                if (track.optString("kind").lowercase() in setOf("thumbnails", "chapters", "metadata") || title.isBlank() || file == null) null
                else Track(file.toString(), title)
            }.sortedBy { !it.url.substringBefore('?').endsWith(".vtt", ignoreCase = true) }
                .distinctBy { it.lang.lowercase() }
        }.orEmpty()
        val streams = urls.distinct().map { video(it, label, page, tracks) }
        return streams + direct.map { stream ->
            val address = resolve(stream.videoUrl.orEmpty(), page) ?: return@map stream
            video(address, label, page, (tracks + stream.subtitleTracks).distinctBy { it.url })
        }
    }

    private companion object {
        val english = Regex("""(?:en|eng|english)(?:[- (].*)?""", RegexOption.IGNORE_CASE)
        val identifier = Regex("[A-Za-z0-9_-]+")
        val playerTitle = Regex("""(?i)\bfile\s+(\d+)""")
        val playerId = Regex("""\b(?:fileId|mediaId)\s*[:=]\s*['"]([^'"]+)['"]""")
    }
}

// Ported from AppleTV/NativeCatalogue.swift, based on Yuzono's Apache-2.0 AnikotoTheme.
private object KaiQuery {
    fun encode(input: String): String {
        var value = substitute(input, "AP6GeR8H0lwUz1", "UAz8Gwl10P6ReH")
        value = encode(value, "ItFKjuWokn4ZpB")
        value = encode(value, "fOyt97QWFB3")
        value = substitute(value, "1majSlPQd2M5", "da1l2jSmP5QM")
        value = substitute(value, "CPYvHj09Au3", "0jHA9CPYu3v")
        return base64(encode(value.reversed(), "736y1uTJpBLUX").toByteArray())
    }

    private fun substitute(value: String, from: String, to: String): String {
        val mapping = from.zip(to).toMap()
        return buildString(value.length) { value.forEach { append(mapping[it] ?: it) } }
    }

    private fun encode(value: String, key: String): String {
        val permutation = IntArray(256) { it }
        var j = 0
        for (i in permutation.indices) {
            j = (j + permutation[i] + key[i % key.length].code) % 256
            swap(permutation, i, j)
        }
        var i = 0
        j = 0
        val bytes = value.toByteArray()
        for (index in bytes.indices) {
            i = (i + 1) % 256
            j = (j + permutation[i]) % 256
            swap(permutation, i, j)
            bytes[index] = (bytes[index].toInt() xor permutation[(permutation[i] + permutation[j]) % 256]).toByte()
        }
        return base64(bytes)
    }

    private fun swap(values: IntArray, a: Int, b: Int) {
        val value = values[a]
        values[a] = values[b]
        values[b] = value
    }

    private fun base64(bytes: ByteArray): String = Base64.encodeToString(bytes, Base64.URL_SAFE or Base64.NO_WRAP)
}

// Reads the player response format already handled by the tvOS adapter.
private object KaiEnvelope {
    fun playlist(value: String): String? {
        if (value.isBlank() || value.length > 64_000) return null
        return try {
            val bytes = Base64.decode(value, Base64.URL_SAFE)
            val cipher = Cipher.getInstance("AES/CBC/PKCS5Padding")
            val key = SecretKeySpec("i?LMTAx0Q6,:}50U".toByteArray().copyOf(32), "AES")
            cipher.init(Cipher.DECRYPT_MODE, key, IvParameterSpec("W0;27ToaUpl_P%'c".toByteArray()))
            JSONObject(cipher.doFinal(bytes).toString(Charsets.UTF_8)).getString("file")
        } catch (_: GeneralSecurityException) {
            null
        } catch (_: IllegalArgumentException) {
            null
        } catch (_: JSONException) {
            null
        }
    }
}
