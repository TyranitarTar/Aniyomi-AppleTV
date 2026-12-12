import argparse
import json
import re
import shutil
import subprocess
from pathlib import Path
from zipfile import ZipFile


# Stable source IDs match the Kotlin overrides, independent of display names.
SOURCES = {
    "eu.kanade.tachiyomi.animeextension.en.animetvkai": ("AnimeKai (Mizuyomi)", "en", "https://animekaitv.to", "7714584944046187504"),
    "eu.kanade.tachiyomi.animeextension.en.animetvpahe": ("AnimePahe (Mizuyomi)", "en", "https://animepahe.ng", "7539197491738241031"),
    "eu.kanade.tachiyomi.animeextension.fr.animetvsama": ("Anime-Sama (Mizuyomi)", "fr", "https://anime-sama.to", "4537718183746834725"),
}
PROJECT = "https://github.com/TyranitarTar/AnimeTV-Aniyomi-Repo"
APPLE_TV = Path(__file__).resolve().parents[1] / "AppleTV"


def command(*args):
    return subprocess.check_output(args, text=True, encoding="utf-8")


def inspect_apk(apk, aapt, apksigner):
    badging = command(aapt, "dump", "badging", apk)
    package_info = re.search(r"^package: name='([^']+)' versionCode='(\d+)' versionName='([^']+)'", badging, re.M)
    if not package_info:
        raise ValueError(f"{apk.name} has no Android package or version")
    package, code, version = package_info.groups()
    if package not in SOURCES or version != f"14.{code}" or int(code) < 1:
        raise ValueError(f"{apk.name} has an unexpected package or extension version")
    name, lang, base_url, source_id = SOURCES[package]
    if "uses-feature: name='tachiyomi.animeextension'" not in badging:
        raise ValueError(f"{apk.name} lacks Aniyomi's extension feature")
    if f"application-label:'Aniyomi: {name}'" not in badging:
        raise ValueError(f"{apk.name} has an unexpected application label")
    icon_entry = re.search(r"^application: .*\bicon='([^']+)'", badging, re.M)
    if not icon_entry:
        raise ValueError(f"{apk.name} has no Android application icon")
    with ZipFile(apk) as archive:
        icon = archive.read(icon_entry[1])
    if not icon.startswith(b"\x89PNG\r\n\x1a\n"):
        raise ValueError(f"{apk.name} must supply a PNG application icon")

    signature = command(apksigner, "verify", "--print-certs", apk)
    fingerprints = re.findall(r"^Signer #\d+ certificate SHA-256 digest: ([\da-fA-F]{64})$", signature, re.M)
    if len(fingerprints) != 1:
        raise ValueError(f"{apk.name} must have exactly one signer")
    return {
        "name": f"Aniyomi: {name}",
        "pkg": package,
        "apk": f"{package}-v{version}.apk",
        "lang": lang,
        "code": int(code),
        "version": version,
        "nsfw": 0,
        "sources": [{"name": name, "lang": lang, "id": source_id, "baseUrl": base_url, "versionId": 1}],
    }, fingerprints[0].lower(), icon


def build_feed(output, apks, aapt, apksigner):
    entries = [(apk, *inspect_apk(apk, aapt, apksigner)) for apk in apks]
    packages = [entry["pkg"] for _, entry, _, _ in entries]
    if sorted(packages) != sorted(SOURCES):
        raise ValueError("Provide one APK for each configured source")
    fingerprints = {fingerprint for _, _, fingerprint, _ in entries}
    if len(fingerprints) != 1:
        raise ValueError("All extensions must use the same signing certificate")
    if len({icon for _, _, _, icon in entries}) != len(entries):
        raise ValueError("Each extension must have its own icon")

    output.mkdir(parents=True, exist_ok=False)
    (output / "apk").mkdir()
    (output / "icon").mkdir()
    shutil.copyfile(APPLE_TV / "ThirdPartyLicenses.txt", output / "ThirdPartyLicenses.txt")
    index = []
    for apk, entry, _, icon in sorted(entries, key=lambda item: item[1]["pkg"]):
        shutil.copyfile(apk, output / "apk" / entry["apk"])
        (output / "icon" / f'{entry["pkg"]}.png').write_bytes(icon)
        index.append(entry)
    write_json(output / "index.min.json", index)
    write_json(output / "repo.json", {
        "meta": {
            "name": "Mizuyomi Android",
            "website": PROJECT,
            "signingKeyFingerprint": fingerprints.pop(),
        },
    })


def write_json(path, data):
    path.write_text(json.dumps(data, separators=(",", ":"), ensure_ascii=False) + "\n", encoding="utf-8")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Build an Aniyomi feed from the signed Mizuyomi APKs.")
    parser.add_argument("--aapt", required=True, type=Path)
    parser.add_argument("--apksigner", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("apks", type=Path, nargs=len(SOURCES))
    args = parser.parse_args()
    build_feed(args.output, args.apks, args.aapt, args.apksigner)
