package appletv.backend;

import java.io.File;
import java.io.IOException;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;
import java.net.URL;
import java.net.URLClassLoader;
import java.nio.file.AtomicMoveNotSupportedException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.util.Locale;
import java.util.jar.JarEntry;
import java.util.jar.JarFile;
import java.util.jar.JarOutputStream;
import miwayomi.extension.PackageTools;

public final class ExtensionConverter {
    private static final String REPAIR_MARKER = "META-INF/appletv-converter-v1";
    private static final String MIWAYOMI_MARKER = "META-INF/miwayomi-jarfixed";

    public static boolean isAnime(File apk) {
        var metadata = PackageTools.INSTANCE.parseMeta(apk);
        return metadata != null && metadata.isAnime();
    }

    public static void repairInstalled(Path extensions) throws IOException {
        if (!Files.isDirectory(extensions)) return;
        try (var apks = Files.newDirectoryStream(extensions, file ->
                Files.isRegularFile(file) && file.toString().toLowerCase(Locale.ROOT).endsWith(".apk"))) {
            for (var apk : apks) {
                String name = apk.getFileName().toString();
                var jar = apk.resolveSibling(name.substring(0, name.length() - 4) + ".jar");
                try {
                    if (isAnime(apk.toFile()) && !isCurrent(apk, jar)) {
                        convert(apk.toFile(), jar.toFile());
                    }
                } catch (Exception error) {
                    System.err.println("[extension converter] Could not repair " + name + ": " + error.getMessage());
                }
            }
        }
    }

    private static boolean isCurrent(Path apk, Path jar) {
        try (var cache = new JarFile(jar.toFile())) {
            return cache.getJarEntry(REPAIR_MARKER) != null &&
                Files.getLastModifiedTime(jar).compareTo(Files.getLastModifiedTime(apk)) >= 0;
        } catch (IOException error) {
            return false;
        }
    }

    public static void convert(File apk, File jar) throws IOException {
        Path destination = jar.toPath().toAbsolutePath();
        Path work = Files.createTempDirectory(destination.getParent(), ".apk-conversion-");
        try {
            Path translated = work.resolve("translated.jar");
            Upstream.run(apk, translated.toFile());
            Path result = work.resolve("result.jar");
            writeCache(translated, result);
            try {
                Files.move(result, destination, StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING);
            } catch (AtomicMoveNotSupportedException error) {
                Files.move(result, destination, StandardCopyOption.REPLACE_EXISTING);
            }
            System.out.println("[extension converter] Converted " + apk.getName());
        } finally {
            try (var files = Files.newDirectoryStream(work)) {
                for (var file : files) Files.deleteIfExists(file);
            }
            Files.deleteIfExists(work);
        }
    }

    private static void writeCache(Path translated, Path result) throws IOException {
        try (var input = new JarFile(translated.toFile());
             var output = new JarOutputStream(Files.newOutputStream(result))) {
            if (input.stream().noneMatch(entry -> entry.getName().endsWith(".class"))) {
                throw new IOException("Converted APK contains no classes");
            }
            var entries = input.entries();
            while (entries.hasMoreElements()) {
                var entry = entries.nextElement();
                output.putNextEntry(new JarEntry(entry.getName()));
                if (!entry.isDirectory()) {
                    try (var data = input.getInputStream(entry)) {
                        data.transferTo(output);
                    }
                }
                output.closeEntry();
            }
            for (var marker : new String[] { REPAIR_MARKER, MIWAYOMI_MARKER }) {
                output.putNextEntry(new JarEntry(marker));
                output.closeEntry();
            }
        }
    }

    private static final class Upstream {
        private static final URLClassLoader LOADER;
        private static final Object TOOLS;
        private static final Method CONVERT;

        static {
            try {
                var jar = Path.of("/app/extension-converter.jar").toUri().toURL();
                // The converter and Miwayomi bundle different versions of their JVM dependencies.
                LOADER = new URLClassLoader(new URL[] { jar }, ClassLoader.getPlatformClassLoader());
                var type = Class.forName("mextensionserver.util.PackageTools", true, LOADER);
                TOOLS = type.getField("INSTANCE").get(null);
                CONVERT = type.getMethod("dex2jar", File.class, File.class);
            } catch (ReflectiveOperationException | IOException error) {
                throw new ExceptionInInitializerError(error);
            }
        }

        private static void run(File apk, File translated) throws IOException {
            var thread = Thread.currentThread();
            var previous = thread.getContextClassLoader();
            thread.setContextClassLoader(LOADER);
            try {
                CONVERT.invoke(TOOLS, apk, translated);
                try (var errors = Files.newDirectoryStream(translated.toPath().getParent(), "*-error.txt")) {
                    if (errors.iterator().hasNext()) throw new IOException("Upstream APK conversion was incomplete");
                }
            } catch (InvocationTargetException error) {
                throw new IOException("Upstream APK conversion failed", error.getCause());
            } catch (ReflectiveOperationException error) {
                throw new IOException("Could not start the upstream APK converter", error);
            } finally {
                thread.setContextClassLoader(previous);
            }
        }
    }
}
