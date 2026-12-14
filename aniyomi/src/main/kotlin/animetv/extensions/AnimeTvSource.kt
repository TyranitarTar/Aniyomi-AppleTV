package animetv.extensions

import eu.kanade.tachiyomi.animesource.model.SAnime
import eu.kanade.tachiyomi.animesource.model.SEpisode
import eu.kanade.tachiyomi.animesource.model.Track
import eu.kanade.tachiyomi.animesource.model.Video
import eu.kanade.tachiyomi.animesource.online.AnimeHttpSource
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.Headers
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.Request
import okhttp3.Response
import org.json.JSONException
import org.json.JSONObject
import org.jsoup.Jsoup
import org.jsoup.nodes.Document
import org.jsoup.nodes.Element
import rx.Observable
import rx.schedulers.Schedulers
import java.io.IOException
import java.util.concurrent.TimeUnit

abstract class AnimeTvSource : AnimeHttpSource() {
    final override val supportsLatest = true
    protected val root by lazy { baseUrl.toHttpUrl() }

    @Suppress("OVERRIDE_DEPRECATION")
    final override fun fetchVideoList(episode: SEpisode): Observable<List<Video>> =
        Observable.fromCallable { videos(episode) }.subscribeOn(Schedulers.io())

    final override suspend fun getVideoList(episode: SEpisode): List<Video> =
        withContext(Dispatchers.IO) { videos(episode) }

    protected abstract fun videos(episode: SEpisode): List<Video>

    protected fun endpoint(path: String, vararg params: Pair<String, String>): HttpUrl {
        val url = root.resolve(path) ?: error("Invalid source path")
        return url.newBuilder().apply {
            params.forEach { (key, value) -> addQueryParameter(key, value) }
        }.build()
    }

    protected fun request(url: HttpUrl, requestHeaders: Headers = headers): Request =
        Request.Builder().url(url).headers(requestHeaders).build()

    protected fun resolve(address: String, page: HttpUrl = root): HttpUrl? {
        if (address.isBlank()) return null
        return page.resolve(address)?.takeIf {
            it.isHttps && it.username.isEmpty() && it.password.isEmpty() &&
                '.' in it.host && it.host.last().isLetter() && !it.host.endsWith(".local")
        }
    }

    protected fun localUrl(address: String, page: HttpUrl = root): HttpUrl? =
        resolve(address, page)?.takeIf { it.host == root.host && it.port == root.port }

    protected fun Response.document(): Document =
        Jsoup.parse(bodyText(), request.url.toString())

    protected fun document(url: HttpUrl, referer: HttpUrl? = null, timeoutSeconds: Long? = null): Document {
        val pageHeaders = if (referer == null) headers else headers.newBuilder()
            .set("Referer", referer.toString()).build()
        val call = client.newCall(request(url, pageHeaders))
        timeoutSeconds?.let { call.timeout().timeout(it, TimeUnit.SECONDS) }
        return call.execute().use { it.document() }
    }

    protected fun json(url: HttpUrl, referer: HttpUrl, timeoutSeconds: Long? = null): JSONObject {
        val ajaxHeaders = headers.newBuilder()
            .set("Accept", "application/json")
            .set("Referer", referer.toString())
            .set("X-Requested-With", "XMLHttpRequest")
            .build()
        val call = client.newCall(request(url, ajaxHeaders))
        timeoutSeconds?.let { call.timeout().timeout(it, TimeUnit.SECONDS) }
        return call.execute().use {
            JSONObject(it.bodyText()).apply {
                val status = optInt("status")
                if (status >= 400) throw IOException("$name returned HTTP $status")
            }
        }
    }

    private fun Response.bodyText(): String {
        if (!isSuccessful) throw IOException("$name returned HTTP $code")
        val input = body.source()
        if (input.request(5_000_001)) throw IOException("$name returned an oversized response")
        return input.readUtf8()
    }

    protected fun card(title: String, url: HttpUrl, image: Element?, page: HttpUrl): SAnime =
        SAnime.create().apply {
            this.title = title
            setUrlWithoutDomain(url.toString())
            thumbnail_url = imageUrl(image, page)
        }

    protected fun imageUrl(image: Element?, page: HttpUrl): String? =
        image?.let { resolve(it.attr("data-src").ifBlank { it.attr("src") }, page) }?.toString()

    protected fun details(response: Response, descriptionSelector: String): SAnime =
        details(response.document(), response.request.url, descriptionSelector)

    protected fun details(doc: Document, page: HttpUrl, descriptionSelector: String): SAnime =
        SAnime.create().apply {
            setUrlWithoutDomain(page.toString())
            title = doc.selectFirst("meta[property=og:title]")?.attr("content")
                ?.ifBlank { doc.title() } ?: doc.title()
            description = doc.selectFirst(descriptionSelector)?.text()
                ?.takeIf(String::isNotBlank) ?: doc.selectFirst("meta[name=description]")?.attr("content")
            thumbnail_url = doc.selectFirst("meta[property=og:image]")?.attr("content")
                ?.let { resolve(it, page)?.toString() }
        }

    protected fun episode(name: String, number: Float, path: String): SEpisode =
        SEpisode.create().apply {
            this.name = name
            episode_number = number
            url = path
        }

    protected fun Document.scripts(): String = select("script").joinToString("\n") { it.data() }

    protected fun mirror(resolve: () -> List<Video>): List<Video> = try {
        resolve()
    } catch (_: IOException) {
        emptyList()
    } catch (_: JSONException) {
        emptyList()
    }

    protected fun playable(url: HttpUrl): Boolean =
        url.encodedPath.substringAfterLast('.').lowercase() in setOf("m3u8", "mp4", "m4v", "mov")

    protected fun video(url: HttpUrl, label: String, referer: HttpUrl, tracks: List<Track> = emptyList()): Video {
        val origin = referer.newBuilder().encodedPath("/").query(null).fragment(null).build().toString()
        val videoHeaders = headers.newBuilder()
            .set("Referer", origin)
            .set("Origin", origin.removeSuffix("/"))
            .build()
        return Video(url.toString(), label, url.toString(), headers = videoHeaders, subtitleTracks = tracks)
    }

    protected fun directVideos(doc: Document, page: HttpUrl, label: String): List<Video> {
        val scripts = doc.scripts()
        val addresses = doc.select("video[src], video source[src]").map { it.attr("src") } +
            (listOf(scripts) + unpackScripts(scripts)).flatMap { script ->
                mediaUrl.findAll(script.replace("\\/", "/")).map { it.groupValues[1] }.toList()
            }
        val tracks = doc.select("track[src]").mapNotNull { track ->
            val url = resolve(track.attr("src"), page) ?: return@mapNotNull null
            Track(url.toString(), track.attr("label").ifBlank { track.attr("srclang").ifBlank { "Subtitles" } })
        }
        return addresses.mapNotNull { resolve(it, page) }.filter(::playable).distinct()
            .map { video(it, label, page, tracks) }
    }

    private fun unpackScripts(scripts: String): List<String> =
        packedScript.findAll(scripts).take(4).mapNotNull { match ->
            val (encoded, radixText, dictionary) = match.destructured
            val radix = radixText.toIntOrNull()?.takeIf { it in 2..62 } ?: return@mapNotNull null
            if (encoded.length > 350_000) return@mapNotNull null
            val table = dictionary.split('|')
            tokens.replace(encoded.replace("\\'", "'")) { token ->
                val index = token.value.fold(0L) { total, letter ->
                    val digit = alphabet.indexOf(letter)
                    if (digit !in 0 until radix) return@replace token.value
                    total * radix + digit
                }
                if (index < table.size) table[index.toInt()].ifEmpty { token.value } else token.value
            }
        }.toList()

    private companion object {
        const val alphabet = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"
        val tokens = Regex("""\b[0-9A-Za-z]{1,6}\b""")
        val mediaUrl = Regex("""(?i)["']([^"'<>\s]+\.(?:m3u8|mp4|m4v|mov)(?:\?[^"'<>\s]*)?)["']""")
        val packedScript = Regex("""(?s)\}\s*\(\s*'((?:\\.|[^'\\])*)'\s*,\s*(\d+)\s*,\s*\d+\s*,\s*'((?:\\.|[^'\\])*)'\.split\('\|'\)""")
    }
}
