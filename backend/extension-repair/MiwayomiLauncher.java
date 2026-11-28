package appletv.backend;

import java.nio.file.Path;

public final class MiwayomiLauncher {
    public static void main(String[] arguments) throws Exception {
        ExtensionConverter.repairInstalled(Path.of("/data/extensions"));
        DashHls.start();
        miwayomi.MainKt.main(arguments);
    }
}
