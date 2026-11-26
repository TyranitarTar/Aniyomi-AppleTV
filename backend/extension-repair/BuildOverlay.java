package appletv.backend;

import java.nio.file.Files;
import java.nio.file.Path;
import java.util.jar.JarFile;
import org.objectweb.asm.ClassReader;
import org.objectweb.asm.ClassWriter;
import org.objectweb.asm.Label;
import org.objectweb.asm.Opcodes;
import org.objectweb.asm.commons.ClassRemapper;
import org.objectweb.asm.commons.Remapper;
import org.objectweb.asm.tree.ClassNode;
import org.objectweb.asm.tree.MethodNode;

public final class BuildOverlay {
    private static final String PACKAGE_TOOLS = "miwayomi/extension/PackageTools";
    private static final String CONVERTER = "appletv/backend/ExtensionConverter";
    private static final String CONVERT = "(Ljava/io/File;Ljava/io/File;)V";

    public static void main(String[] arguments) throws Exception {
        Path output = Path.of(arguments[2]);
        try (var upstream = new JarFile(arguments[0]); var converter = new JarFile(arguments[1])) {
            writeLoader(output, upstream);
            writeAndroidDateClasses(output, converter);
        }
    }

    private static void writeLoader(Path output, JarFile upstream) throws Exception {
        var node = new ClassNode();
        try (var code = upstream.getInputStream(upstream.getJarEntry(PACKAGE_TOOLS + ".class"))) {
            new ClassReader(code).accept(node, 0);
        }
        var stock = node.methods.stream()
            .filter(method -> method.name.equals("dex2jar") && method.desc.equals(CONVERT))
            .findFirst().orElseThrow();
        stock.name = "convertWithStockLoader";
        var method = new MethodNode(stock.access, "dex2jar", CONVERT, null, null);
        var useStock = new Label();
        method.visitCode();
        method.visitVarInsn(Opcodes.ALOAD, 1);
        method.visitMethodInsn(Opcodes.INVOKESTATIC, CONVERTER, "isAnime", "(Ljava/io/File;)Z", false);
        method.visitJumpInsn(Opcodes.IFEQ, useStock);
        method.visitVarInsn(Opcodes.ALOAD, 1);
        method.visitVarInsn(Opcodes.ALOAD, 2);
        method.visitMethodInsn(Opcodes.INVOKESTATIC, CONVERTER, "convert", CONVERT, false);
        method.visitInsn(Opcodes.RETURN);
        method.visitLabel(useStock);
        method.visitFrame(Opcodes.F_SAME, 0, null, 0, null);
        method.visitVarInsn(Opcodes.ALOAD, 0);
        method.visitVarInsn(Opcodes.ALOAD, 1);
        method.visitVarInsn(Opcodes.ALOAD, 2);
        method.visitMethodInsn(Opcodes.INVOKEVIRTUAL, PACKAGE_TOOLS, stock.name, CONVERT, false);
        method.visitInsn(Opcodes.RETURN);
        method.visitMaxs(3, 3);
        method.visitEnd();
        node.methods.add(method);
        var writer = new ClassWriter(0);
        node.accept(writer);
        writeClass(output.resolve(PACKAGE_TOOLS + ".class"), writer.toByteArray());
    }

    private static void writeAndroidDateClasses(Path output, JarFile converter) throws Exception {
        var entries = converter.entries();
        while (entries.hasMoreElements()) {
            var entry = entries.nextElement();
            if (!entry.getName().startsWith("xyz/nulldev/androidcompat/replace/") || !entry.getName().endsWith(".class")) {
                continue;
            }
            try (var code = converter.getInputStream(entry)) {
                var writer = new ClassWriter(0);
                new ClassReader(code).accept(new ClassRemapper(writer, new Remapper() {
                    @Override public String map(String name) {
                        // Miwayomi's GraalJS bundle contains the ICU runtime in a relocated package.
                        return name.startsWith("com/ibm/icu/") ? "org/graalvm/shadowed/" + name : name;
                    }
                }), 0);
                writeClass(output.resolve(entry.getName()), writer.toByteArray());
            }
        }
    }

    private static void writeClass(Path path, byte[] data) throws Exception {
        Files.createDirectories(path.getParent());
        Files.write(path, data);
    }
}
