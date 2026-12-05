import argparse
import hashlib
import json
import re
import shutil
import subprocess
from pathlib import Path


SOURCES = {
    "eu.kanade.tachiyomi.animeextension.en.animetvkai": ("AnimeKai (Anime TV)", "en", "https://animekaitv.to"),
    "eu.kanade.tachiyomi.animeextension.fr.animetvsama": ("Anime-Sama (Anime TV)", "fr", "https://anime-sama.to"),
}
PROJECT = "https://github.com/TyranitarTar/Aniyomi-AppleTV"
APPLE_TV = Path(__file__).resolve().parents[1] / "AppleTV"
ICON = APPLE_TV / "Assets.xcassets/FoxMark.imageset/Fox.png"


def command(*args):
    return subprocess.check_output(args, text=True, encoding="utf-8")


def source_id(name, language):
    digest = hashlib.md5(f"{name.lower()}/{language}/1".encode(), usedforsecurity=False).digest()
    return str(int.from_bytes(digest[:8], "big") & ((1 << 63) - 1))


def inspect_apk(apk, aapt, apksigner):
    badging = command(aapt, "dump", "badging", apk)
    package_info = re.search(r"^package: name='([^']+)' versionCode='(\d+)' versionName='([^']+)'", badging, re.M)
    if not package_info:
        raise ValueError(f"{apk.name} has no Android package or version")
    package, code, version = package_info.groups()
    if package not in SOURCES or version != f"14.{code}" or int(code) < 1:
        raise ValueError(f"{apk.name} has an unexpected package or extension version")
    name, lang, base_url = SOURCES[package]
    if "uses-feature: name='tachiyomi.animeextension'" not in badging:
        raise ValueError(f"{apk.name} lacks Aniyomi's extension feature")
    if f"application-label:'Aniyomi: {name}'" not in badging:
        raise ValueError(f"{apk.name} has an unexpected application label")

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
        "sources": [{"name": name, "lang": lang, "id": source_id(name, lang), "baseUrl": base_url, "versionId": 1}],
    }, fingerprints[0].lower()


def build_feed(output, apks, aapt, apksigner):
    entries = [(apk, *inspect_apk(apk, aapt, apksigner)) for apk in apks]
    packages = [entry["pkg"] for _, entry, _ in entries]
    if sorted(packages) != sorted(SOURCES):
        raise ValueError("Provide one AnimeKai APK and one Anime-Sama APK")
    fingerprints = {fingerprint for _, _, fingerprint in entries}
    if len(fingerprints) != 1:
        raise ValueError("Both extensions must use the same signing certificate")

    output.mkdir(parents=True, exist_ok=False)
    (output / "apk").mkdir()
    (output / "icon").mkdir()
    shutil.copyfile(APPLE_TV / "ThirdPartyLicenses.txt", output / "ThirdPartyLicenses.txt")
    index = []
    for apk, entry, _ in sorted(entries, key=lambda item: item[1]["pkg"]):
        shutil.copyfile(apk, output / "apk" / entry["apk"])
        shutil.copyfile(ICON, output / "icon" / f'{entry["pkg"]}.png')
        index.append(entry)
    write_json(output / "index.min.json", index)
    write_json(output / "repo.json", {
        "meta": {
            "name": "Anime TV Extensions",
            "website": PROJECT,
            "signingKeyFingerprint": fingerprints.pop(),
        },
    })


def write_json(path, data):
    path.write_text(json.dumps(data, separators=(",", ":"), ensure_ascii=False) + "\n", encoding="utf-8")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Build an Aniyomi feed from the two signed Anime TV APKs.")
    parser.add_argument("--aapt", required=True, type=Path)
    parser.add_argument("--apksigner", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("apks", type=Path, nargs=2)
    args = parser.parse_args()
    build_feed(args.output, args.apks, args.aapt, args.apksigner)
