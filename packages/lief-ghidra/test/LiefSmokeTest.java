import ghidra.app.script.GhidraScript;
import ghidra.app.util.importer.MessageLog;
import lief.Utils;
import lief.elf.Binary;
import lief.ghidra.core.NativeBridge;
import lief.ghidra.plugins.analyzers.elf.RelocationsAnalyzer;

public class LiefSmokeTest extends GhidraScript {
    @Override
    public void run() throws Exception {
        NativeBridge.init();
        if (!NativeBridge.isLoaded()) {
            throw new IllegalStateException("LIEF native bridge did not load");
        }
        Utils.Version version = Utils.getVersion();
        String actual = String.format("%d.%d.%d", version.major(), version.minor(), version.patch());
        if (!actual.equals(getScriptArgs()[0])) {
            throw new IllegalStateException("Unexpected native LIEF version: " + actual);
        }

        String path = currentProgram.getExecutablePath();
        if (!lief.elf.Utils.isELF(path)) {
            throw new IllegalStateException("Native ELF recognition failed");
        }
        Binary binary = Binary.parse(path);
        if (binary == null || binary.getImageBase() != currentProgram.getImageBase().getOffset()) {
            throw new IllegalStateException("Native ELF parse disagrees with Ghidra's image base");
        }
        if (!binary.getRelocations().hasNext()) {
            throw new IllegalStateException("Native ELF parse lost fixture relocations");
        }

        RelocationsAnalyzer analyzer = new RelocationsAnalyzer();
        MessageLog log = new MessageLog();
        if (!analyzer.canAnalyze(currentProgram) ||
            !analyzer.added(currentProgram, currentProgram.getMemory(), monitor, log)) {
            throw new IllegalStateException("LIEF analyzer failed: " + log);
        }
        println("LIEF_GHIDRA_SMOKE_OK version=" + actual);
    }
}
