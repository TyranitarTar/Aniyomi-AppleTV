package animetv.extensions

import eu.kanade.tachiyomi.animesource.model.AnimeFilterList
import eu.kanade.tachiyomi.animesource.model.AnimesPage
import eu.kanade.tachiyomi.animesource.model.SAnime
import eu.kanade.tachiyomi.animesource.model.SEpisode
import eu.kanade.tachiyomi.animesource.model.Video
import okhttp3.HttpUrl
import okhttp3.Response
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import java.io.IOException

class AnimePahe : AnimeTvSource() {
    // Keep existing Aniyomi library entries linked across display name changes.
    override val id: Long = 7539197491738241031L
    override val name = "AnimePahe (Mizuyomi)"
    override val lang = "en"
    override val baseUrl = "https://animepahe.ng"

    override fun popularAnimeRequest(page: Int) = seriesRequest(page, "popular")

    override fun latestUpdatesRequest(page: Int) = seriesRequest(page, "update")

    private fun seriesRequest(page: Int, order: String) =
        request(endpoint("/series/", "page" to page.toString(), "status" to "", "type" to "", "order" to order))

    override fun searchAnimeRequest(page: Int, query: String, filters: AnimeFilterList) =
        if (query.isBlank()) popularAnimeRequest(page) else
            request(endpoint(if (page > 1) "/page/$page/" else "/", "s" to query))

    override fun popularAnimeParse(response: Response) = listing(response)

    override fun latestUpdatesParse(response: Response) = listing(response)

    override fun searchAnimeParse(response: Response) = listing(response)

    private fun listing(response: Response): AnimesPage {
        val page = response.request.url
        val doc = response.document()
        val result = doc.select(".listupd article.bs .bsx > a[href]").mapNotNull { item ->
            val url = localUrl(item.attr("href"), page) ?: return@mapNotNull null
            val parts = url.pathSegments.filter(String::isNotEmpty)
            if (parts.size != 2 || parts.first() != "series") return@mapNotNull null
            val title = item.attr("title").ifBlank { item.selectFirst("h2")?.text().orEmpty() }
            if (title.isBlank()) return@mapNotNull null
            card(title, url, item.selectFirst("img"), page)
        }.distinctBy { it.url }
        return AnimesPage(result, doc.selectFirst(".hpage a.r, .pagination a.next") != null)
    }

    override fun animeDetailsParse(response: Response): SAnime {
        val page = response.request.url
        val doc = response.document()
        return details(doc, page, ".synp .entry-content").apply {
            doc.selectFirst("h1.entry-title")?.text()?.takeIf(String::isNotBlank)?.let { title = it }
            thumbnail_url = imageUrl(doc.selectFirst(".thumbook .thumb img"), page) ?: thumbnail_url
            genre = doc.select(".genxed a").eachText().joinToString().ifEmpty { null }
        }
    }

    override fun episodeListParse(response: Response): List<SEpisode> {
        val page = response.request.url
        val doc = response.document()
        return doc.select(".eplister li > a[href]").mapNotNull { link ->
            val url = localUrl(link.attr("href"), page) ?: return@mapNotNull null
            if (url.pathSegments.count(String::isNotEmpty) != 1) return@mapNotNull null
            val number = link.selectFirst(".epl-num")?.text() ?: return@mapNotNull null
            val ordinal = number.toFloatOrNull()?.takeIf(Float::isFinite) ?: return@mapNotNull null
            episode("Episode $number", ordinal, url.encodedPath)
        }.distinctBy { it.url }.sortedByDescending { it.episode_number }
    }

    override fun videos(episode: SEpisode): List<Video> {
        val page = localUrl(episode.url) ?: throw IOException("Invalid AnimePahe episode URL")
        val doc = document(page)
        // Avoid unpacking every script on the common Blogger path.
        val url = doc.selectFirst("#pembed iframe[src]")?.let { resolve(it.attr("src"), page) }
        if (url != null && url.host == "www.blogger.com" && url.encodedPath == "/video.g") {
            val streams = mirror {
                val player = document(url, page, timeoutSeconds = 10)
                val data = player.selectFirst("c-wiz[data-p]")?.attr("data-p").orEmpty()
                bloggerVideos(data, url)
            }
            if (streams.isNotEmpty()) return streams
        }
        return directVideos(doc, page, "AnimePahe")
    }

    // Blogger puts a marker in place of the first bracket of its player JSON array.
    private fun bloggerVideos(data: String, page: HttpUrl): List<Video> {
        if (!data.startsWith("%.@.")) return emptyList()
        val formats = try {
            val payload = JSONArray("[" + data.drop(4)).optJSONArray(7)?.opt(7) as? String
                ?: return emptyList()
            JSONObject(payload).optJSONObject("streamingData")?.optJSONArray("formats") ?: return emptyList()
        } catch (_: JSONException) {
            return emptyList()
        }
        return (0 until formats.length()).mapNotNull { index ->
            val format = formats.optJSONObject(index) ?: return@mapNotNull null
            if (!format.optString("mimeType").startsWith("video/mp4")) return@mapNotNull null
            val url = resolve(format.optString("url"), page) ?: return@mapNotNull null
            if (!url.host.endsWith(".googlevideo.com") || url.encodedPath != "/videoplayback") return@mapNotNull null
            val label = format.optString("qualityLabel").ifBlank { "AnimePahe" }
            video(url, label, page)
        }.distinctBy { it.videoUrl }.sortedBy { it.quality.substringBefore('p').toIntOrNull() ?: Int.MAX_VALUE }
    }
}
