package animetv.extensions

import android.util.Base64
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
import org.jsoup.nodes.Element
import java.io.IOException
import java.security.GeneralSecurityException
import javax.crypto.Cipher
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec

class AnimeKai : AnimeTvSource() {
    override val name = "AnimeKai (Anime TV)"
    override val lang = "en"
    override val baseUrl = "https://animekaitv.to"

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
        return episodeLinks(response.document(), page).mapNotNull { link ->
            val number = link.attr("data-num")
            val ordinal = number.toFloatOrNull()?.takeIf(Float::isFinite) ?: return@mapNotNull null
            val path = episodeUrl(page, number).encodedPath
            episode("Episode $number", ordinal, path)
        }.distinctBy { it.url }.sortedByDescending { it.episode_number }
    }

    private fun episodeLinks(doc: Document, page: HttpUrl): List<Element> {
        val item = doc.selectFirst("#watch-main[data-id]") ?: doc.selectFirst("[data-id], [data-tip]")
        val id = item?.attr("data-id")?.ifBlank { item.attr("data-tip") }
            ?.takeIf { identifier.matches(it) } ?: throw IOException("AnimeKai episode list is unavailable")
        val url = root.newBuilder().addPathSegments("ajax/episode/list").addPathSegment(id)
            .addQueryParameter("vrf", KaiQuery.encode(id)).build()
        val result = json(url, page).getString("result")
        return Jsoup.parseBodyFragment(result).select("a[data-num][data-ids]")
            .filterTo(mutableListOf()) { it.attr("data-ids").isNotBlank() }
    }

    private fun episodeUrl(series: HttpUrl, number: String): HttpUrl =
        series.newBuilder().encodedPath(series.encodedPath.trimEnd('/')).query(null)
            .addPathSegment("ep-$number").build()

    override fun videos(episode: SEpisode): List<Video> {
        val page = localUrl(episode.url) ?: throw IOException("Invalid AnimeKai episode URL")
        val series = localUrl(page.encodedPath.substringBeforeLast('/')) ?: throw IOException("Invalid series URL")
        val number = page.pathSegments.last().removePrefix("ep-")
        val servers = episodeLinks(document(series), series).firstOrNull { it.attr("data-num") == number }
            ?.attr("data-ids") ?: throw IOException("AnimeKai episode is unavailable")
        val result = json(endpoint("/ajax/server/list", "servers" to servers), page).getString("result")
        val nodes = Jsoup.parseBodyFragment(result).select("[data-link-id]:not(.download-icon)")
        return nodes.take(8).flatMap { server ->
            val id = server.attr("data-link-id")
            if (id.isBlank()) return@flatMap emptyList()
            mirror {
                val embed = json(endpoint("/ajax/server", "get" to id), page)
                    .getJSONObject("result").getString("url")
                val url = resolve(embed, page) ?: return@mirror emptyList()
                val label = server.text().ifBlank { url.host }
                if (playable(url)) listOf(video(url, label, page)) else playerVideos(url, page, label)
            }
        }.distinctBy { it.videoUrl }
    }

    private fun playerVideos(url: HttpUrl, referer: HttpUrl, label: String): List<Video> {
        val doc = document(url, referer)
        val page = resolve(doc.location(), url) ?: return emptyList()
        val direct = directVideos(doc, page, label)
        if (direct.isNotEmpty() || "/stream/" !in page.encodedPath) return direct
        val id = doc.selectFirst("[data-id]")?.attr("data-id")?.takeIf(String::isNotBlank)
            ?: playerTitle.find(doc.title())?.groupValues?.get(1)
            ?: playerId.find(doc.scripts())?.groupValues?.get(1) ?: return emptyList()
        val source = page.newBuilder().encodedPath("/stream/getSources").query(null)
            .addQueryParameter("id", id).addQueryParameter("st", "other").apply {
                page.queryParameter("s")?.let { addQueryParameter("s", it) }
            }.build()
        val payload = json(source, page)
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
                val title = track.optString("label")
                val file = resolve(track.optString("file"), page)
                if (track.optString("kind") == "thumbnails" || title.isBlank() || file == null) null
                else Track(file.toString(), title)
            }.sortedBy { !it.url.substringBefore('?').endsWith(".vtt", ignoreCase = true) }
                .distinctBy { it.lang.lowercase() }
        }.orEmpty()
        return urls.distinct().map { video(it, label, page, tracks) }
    }

    private companion object {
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
