package animetv.extensions

import org.jsoup.nodes.Document

internal data class AnimeSamaPresentation(val title: String, val poster: String?) {
    companion object {
        fun from(doc: Document, originalTitle: String): AnimeSamaPresentation {
            val officialTitle = doc.selectFirst("#titreOeuvre")?.text()?.ifBlank { originalTitle } ?: originalTitle
            val alternate = doc.selectFirst("#titreAlter")
            val markedEnglish = doc.selectFirst("#titreAlter[lang=en], #titreAlter[lang^=en-], #titreAlter [lang=en], #titreAlter [lang^=en-]")?.text()
                ?.takeIf(String::isNotBlank)
            // The alternate-title field has no language labels on older pages.
            val title = markedEnglish ?: if (looksEnglish(officialTitle)) officialTitle else {
                alternate?.text()?.split(',')?.asSequence()?.map(String::trim)
                    ?.firstOrNull(::looksEnglish) ?: officialTitle
            }
            val image = doc.selectFirst(".oe-affiche img")
            val poster = image?.attr("data-src")?.ifBlank { image.attr("src") }?.takeIf(String::isNotBlank)
            return AnimeSamaPresentation(title, poster)
        }

        private fun looksEnglish(title: String): Boolean =
            title.any(Char::isWhitespace) && englishWords.containsMatchIn(title)

        private val englishWords = Regex(
            """\b(the|and|of|for|my|your|our|with|from|through|whose|which|about|into|another|you|they|i['’]m|slayer|school|alchemist)\b""",
            RegexOption.IGNORE_CASE,
        )
    }
}
