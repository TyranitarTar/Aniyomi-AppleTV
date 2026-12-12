package animetv.extensions

import android.os.SystemClock
import android.util.LruCache
import eu.kanade.tachiyomi.animesource.model.AnimeFilterList
import eu.kanade.tachiyomi.animesource.model.AnimesPage
import eu.kanade.tachiyomi.animesource.model.SAnime
import eu.kanade.tachiyomi.animesource.model.SEpisode
import eu.kanade.tachiyomi.animesource.model.Video
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withTimeoutOrNull
import okhttp3.HttpUrl
import okhttp3.Response
import org.json.JSONArray
import org.json.JSONException
import org.jsoup.nodes.Document
import org.jsoup.select.Elements
import java.io.IOException

class AnimeSama : AnimeTvSource() {
    // Keep existing Aniyomi library entries linked across display name changes.
    override val id: Long = 4537718183746834725L
    override val name = "Anime-Sama (Mizuyomi)"
    override val lang = "fr"
    override val baseUrl = "https://anime-sama.to"
    private val presentations = LruCache<String, CachedPresentation>(384)
    private val presentationRequests = Semaphore(4)

    override fun popularAnimeRequest(page: Int) = catalogue(page, "", "note")

    override fun latestUpdatesRequest(page: Int) = request(root)

    override fun searchAnimeRequest(page: Int, query: String, filters: AnimeFilterList) =
        catalogue(page, query, if (query.isBlank()) "titre" else null)

    private fun catalogue(page: Int, query: String, sort: String?) =
        request(endpoint("/catalogue/", "search" to query, "page" to page.toString(), "type[]" to "Anime")
            .newBuilder().apply { sort?.let { addQueryParameter("tri", it) } }.build())

    override fun popularAnimeParse(response: Response) = searchAnimeParse(response)

    override fun latestUpdatesParse(response: Response): AnimesPage =
        AnimesPage(cards(response.document().select("#containerAjoutsAnimes .as-carte[data-url]"), response.request.url), false)

    override fun searchAnimeParse(response: Response): AnimesPage {
        val doc = response.document()
        return AnimesPage(
            cards(doc.select("#list_catalog .as-carte[data-url]"), response.request.url),
            doc.selectFirst("#list_pagination a[rel=next]") != null,
        )
    }

    private fun cards(nodes: Elements, page: HttpUrl): List<SAnime> {
        val cards = nodes.mapNotNull { item ->
            val url = localUrl(item.attr("data-url"), page) ?: return@mapNotNull null
            val parts = url.pathSegments.filter(String::isNotEmpty)
            val title = item.attr("data-nom")
            if (parts.size != 2 || parts.first() != "catalogue" || title.isBlank()) return@mapNotNull null
            val series = root.newBuilder().addPathSegments("catalogue").addPathSegment(parts[1]).addPathSegment("").build()
            series to card(title, series, null, page)
        }.distinctBy { it.first }

        // The catalogue cards only have landscape art and do not include alternate titles.
        runBlocking {
            withTimeoutOrNull(8_000) {
                for ((series, anime) in cards) {
                    launch(Dispatchers.IO) {
                        presentationRequests.withPermit {
                            presentation(series, anime.title)?.let { anime.applyPresentation(it, series) }
                        }
                    }
                }
            }
        }
        return cards.map { it.second }
    }

    override fun animeDetailsParse(response: Response): SAnime {
        val page = response.request.url
        val doc = response.document()
        return details(doc, page, ".oe-synopsis p, #synopsis, .anime-synopsis, div.desc").apply {
            applyPresentation(rememberPresentation(page, doc, title), page)
        }
    }

    private fun presentation(page: HttpUrl, originalTitle: String): AnimeSamaPresentation? {
        presentations[page.encodedPath]?.takeIf { it.expiresAt > SystemClock.elapsedRealtime() }?.let {
            return it.value
        }
        return try {
            rememberPresentation(page, document(page, timeoutSeconds = 4), originalTitle)
        } catch (_: IOException) {
            null
        }
    }

    private fun rememberPresentation(page: HttpUrl, doc: Document, originalTitle: String): AnimeSamaPresentation =
        AnimeSamaPresentation.from(doc, originalTitle).also {
            presentations.put(page.encodedPath, CachedPresentation(it, SystemClock.elapsedRealtime() + 21_600_000))
        }

    private fun SAnime.applyPresentation(value: AnimeSamaPresentation, page: HttpUrl) {
        title = value.title
        thumbnail_url = value.poster?.let { resolve(it, page)?.toString() }
    }

    override fun episodeListParse(response: Response): List<SEpisode> {
        val page = response.request.url
        val doc = response.document()
        val seasons = editions(doc, page).groupBy { it.season }
        val result = mutableListOf<SEpisode>()
        var firstFailure: IOException? = null
        for ((season, options) in seasons) {
            val indices = sortedSetOf<Int>()
            for (edition in options) {
                try {
                    indices.addAll(episodePage(edition.url, page).slots.keys)
                } catch (error: IOException) {
                    if (firstFailure == null) firstFailure = error
                }
            }
            for (index in indices) {
                val slot = index + 1
                val path = season.newBuilder().fragment("episode-$slot").build().toString().removePrefix(baseUrl)
                val title = options.first().title
                result += episode("$title · Épisode $slot", slot.toFloat(), path)
            }
        }
        if (firstFailure != null) throw firstFailure
        return result.asReversed()
    }

    override fun videos(episode: SEpisode): List<Video> {
        val location = episodeLocation(episode)
        val index = location.fragment?.removePrefix("episode-")?.toIntOrNull()?.minus(1)
            ?: throw IOException("Épisode Anime-Sama invalide")
        val season = location.newBuilder().fragment(null).build()
        val series = seriesUrl(location)
        return editions(document(series), series).filter { it.season == season }.flatMap { edition ->
            mirror { editionVideos(edition, series, index) }
        }.distinctBy { it.quality to it.videoUrl }
    }

    private fun seriesUrl(episode: HttpUrl): HttpUrl =
        root.newBuilder().addPathSegments("catalogue").addPathSegment(episode.pathSegments[1])
            .addPathSegment("").build()

    private fun episodeLocation(episode: SEpisode): HttpUrl {
        val url = localUrl(episode.url) ?: throw IOException("Épisode Anime-Sama invalide")
        if (url.pathSegments.size != 4 || url.pathSegments.first() != "catalogue") {
            throw IOException("Épisode Anime-Sama invalide")
        }
        return url
    }

    override fun getEpisodeUrl(episode: SEpisode): String =
        seriesUrl(episodeLocation(episode)).toString()

    private fun editions(doc: Document, page: HttpUrl): List<Edition> {
        val result = linkedMapOf<HttpUrl, Edition>()
        val script = doc.scripts().replace(blockComment, "")
        val series = page.pathSegments.take(2)
        fun add(address: String, title: String?) {
            val url = localUrl(address, page) ?: return
            val parts = url.pathSegments.filter(String::isNotEmpty)
            if (parts.size != 4 || parts.take(2) != series || parts[3] !in languages) return
            val season = root.newBuilder().addPathSegments("catalogue").addPathSegment(parts[1])
                .addPathSegment(parts[2]).addPathSegment("").build()
            val edition = season.newBuilder().addPathSegment(parts[3]).addPathSegment("").build()
            val label = title ?: result.values.firstOrNull { it.season == season }?.title
                ?: parts[2].replace(seasonNumber, "Saison $1").replaceFirstChar(Char::uppercase)
            result.putIfAbsent(edition, Edition(edition, season, label, parts[3].uppercase()))
        }
        editionCall.findAll(script).forEach {
            add(it.groupValues[2].trimEnd('/') + "/", it.groupValues[1])
        }
        doc.select("a[href]").forEach { add(it.attr("href"), null) }
        return result.values.toList()
    }

    private fun episodePage(url: HttpUrl, series: HttpUrl): EpisodePage {
        val script = document(url, series).scripts()
        val slots = linkedMapOf<Int, MutableList<String>>()
        for (match in episodeArray.findAll(script)) {
            val group = try {
                JSONArray(match.groupValues[1])
            } catch (_: JSONException) {
                continue
            }
            for (index in 0 until group.length()) {
                val value = group.opt(index) as? String ?: continue
                if (value.isNotBlank()) slots.getOrPut(index) { mutableListOf() }.add(value)
            }
        }
        return EpisodePage(slots, ticket.find(script)?.groupValues?.get(1))
    }

    private fun editionVideos(edition: Edition, series: HttpUrl, index: Int): List<Video> {
        val page = episodePage(edition.url, series)
        return page.slots[index].orEmpty().distinct().take(6).flatMap { value ->
            mirror {
                val address = if (value.startsWith("lien:")) {
                    val token = page.ticket ?: return@mirror emptyList()
                    val request = endpoint("/api/lien.php", "j" to token, "l" to value.removePrefix("lien:"))
                    json(request, edition.url).getString("u")
                } else {
                    value
                }
                val url = resolve(address, edition.url) ?: return@mirror emptyList()
                val label = "${edition.language} · ${url.host}"
                if (playable(url)) listOf(video(url, label, edition.url)) else {
                    val player = document(url, edition.url)
                    val finalUrl = resolve(player.location(), url) ?: return@mirror emptyList()
                    directVideos(player, finalUrl, label)
                }
            }
        }
    }

    private data class Edition(val url: HttpUrl, val season: HttpUrl, val title: String, val language: String)
    private data class EpisodePage(val slots: Map<Int, List<String>>, val ticket: String?)
    private data class CachedPresentation(val value: AnimeSamaPresentation, val expiresAt: Long)

    private companion object {
        val languages = setOf("vf", "vostfr")
        val blockComment = Regex("""(?s)/\*.*?\*/""")
        val editionCall = Regex("""panneauAnime\(\s*["']([^"']+)["']\s*,\s*["']([^"']+)["']\s*\)""")
        val seasonNumber = Regex("""^saison(\d+)$""")
        val episodeArray = Regex("""\bvar\s+eps\d+\s*=\s*(\[(?:"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|[^\]"'])*\])""")
        val ticket = Regex("""\bvar\s+epsJeton\s*=\s*["']([^"']+)["']""")
    }
}
