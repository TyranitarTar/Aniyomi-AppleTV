# syntax=docker/dockerfile:1
FROM ghcr.io/seomavares/miwayomi:0.2.9@sha256:8e7094088565b97091319dfa92b80a8c22497a712e72af09e2470454f5942ec4 AS miwayomi

FROM eclipse-temurin:21-jdk@sha256:8ad118b146aa92da815b576441acd6b42b38236797ad0b6edc8c200b85bb0734 AS build
WORKDIR /build
COPY --from=miwayomi /app/miwayomi-all.jar .
# This release contains the headless converter without the desktop browser engine.
ADD --checksum=sha256:45fd42052750e70663e19ad45669c9cd591df8c89acfcda9a0b15ddd07df57da https://github.com/kodjodevf/M-Extension-Server/releases/download/ios-runtime-v11/MExtensionServer-ios.jar /build/extension-converter.jar
COPY *.java .
COPY web-subtitles.js web-translation.js ./
RUN javac -cp miwayomi-all.jar -d builder BuildOverlay.java \
    && javac -cp miwayomi-all.jar -d classes ExtensionConverter.java MiwayomiLauncher.java DashHls.java SubtitleTranslation.java \
    && java -cp miwayomi-all.jar:builder appletv.backend.BuildOverlay miwayomi-all.jar extension-converter.jar classes web-subtitles.js web-translation.js \
    && jar --create --file extension-repair.jar -C classes .

FROM miwayomi
COPY --chmod=644 --from=build /build/extension-converter.jar /app/extension-converter.jar
COPY --chmod=644 --from=build /build/extension-repair.jar /app/extension-repair.jar
ENTRYPOINT ["sh", "-c", "exec java $JAVA_OPTS -cp /app/extension-repair.jar:/app/miwayomi-all.jar appletv.backend.MiwayomiLauncher --host 0.0.0.0 --port 4567 --data /data --no-open --flaresolverr \"$FLARESOLVERR_URL\""]
