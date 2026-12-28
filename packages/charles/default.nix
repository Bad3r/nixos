{
  lib,
  stdenv,
  fetchurl,
  makeWrapper,
  makeDesktopItem,
  temurin-bin-25,
  # Native libraries for hardware-accelerated graphics rendering
  alsa-lib,
  cups,
  fontconfig,
  freetype,
  glib,
  libdrm,
  libglvnd,
  mesa,
  nss,
  zlib,
  # X11 libraries
  libx11,
  libxau,
  libxcomposite,
  libxcursor,
  libxdamage,
  libxdmcp,
  libxext,
  libxfixes,
  libxi,
  libxinerama,
  libxrandr,
  libxrender,
  libxtst,
  libxcb,
}:

# Performance Tuning for Temurin JDK 25 (Eclipse Adoptium)
# Optimized for powerful systems (24GB+ RAM) running demanding proxy workloads
#
# Memory Allocation:
#   Heap:          8GB committed (Xms/Xmx=8192M), targets 6GB via SoftMaxHeapSize
#   Direct Memory: 4GB (directMemorySize=4096M) - critical for NIO proxy traffic
#   Metaspace:     512M-2GB (metaspaceSize/maxMetaspaceSize)
#   Code Cache:    1GB (codeCacheSize=1024m)
#   Total:         ~16GB allocated, ~13GB typical usage
#
# Garbage Collection (ZGC):
#   Sub-millisecond pause times, concurrent, generational by default on JDK 25
#
# Key Performance Flags:
#   -XX:+AlwaysPreTouch              Pre-touch all heap at startup (eliminates runtime page faults)
#   -XX:+DisableExplicitGC           Prevent System.gc() calls
#   -Djdk.nio.maxCachedBufferSize   1MB per-thread NIO buffer cache
#   -Xss4m                           4MB thread stacks for deep call stacks
#   -Dawt.useSystemAAFontSettings    Use system font antialiasing settings
#
# Note: Java 17+ Swing rendering relies on native X11 libraries for hardware acceleration.

let
  version = "5.2.4";

  heapSize = "8192M";
  directMemorySize = "4096M";
  metaspaceSize = "512M";
  maxMetaspaceSize = "2048M";
  codeCacheSize = "1024m";

  jdk = temurin-bin-25;

  # Match upstream's --enable-native-access list and add zstd_jni for JDK 25 (JEP 472).
  nativeAccessModules = "com.charlesproxy,com.formdev.flatlaf,com.sun.jna,com.github.luben.zstd_jni";

  jvmFlags = lib.concatStringsSep " " [
    "-Xms${heapSize}"
    "-Xmx${heapSize}"
    "-XX:SoftMaxHeapSize=6144M"
    "-XX:MaxDirectMemorySize=${directMemorySize}"
    "-XX:MetaspaceSize=${metaspaceSize}"
    "-XX:MaxMetaspaceSize=${maxMetaspaceSize}"
    "-XX:ReservedCodeCacheSize=${codeCacheSize}"
    "-XX:SoftRefLRUPolicyMSPerMB=50"
    "-Xss4m"
    "-XX:+AlwaysPreTouch"
    "-XX:+DisableExplicitGC"
    "-Djdk.nio.maxCachedBufferSize=1048576"
    "-Djava.awt.headless=false"
    "-Dawt.useSystemAAFontSettings=on"
    "-XX:+PrintCommandLineFlags"
    "-Xlog:gc*:file=/tmp/charles-gc.log:time,level,tags"
    "-XX:+UseZGC"
    "-XX:+UseNUMA"
    "-XX:ZAllocationSpikeTolerance=2"
    "-XX:ZCollectionInterval=5"
    "-XX:ZFragmentationLimit=25"
  ];

  libPath = lib.makeLibraryPath [
    alsa-lib
    cups
    fontconfig
    freetype
    glib
    libdrm
    libglvnd
    mesa
    nss
    stdenv.cc.cc
    zlib
    libx11
    libxau
    libxcomposite
    libxcursor
    libxdamage
    libxdmcp
    libxext
    libxfixes
    libxi
    libxinerama
    libxrandr
    libxrender
    libxtst
    libxcb
  ];

  desktopItem = makeDesktopItem {
    categories = [
      "Network"
      "Development"
      "WebDevelopment"
      "Java"
    ];
    desktopName = "Charles";
    exec = "charles %F";
    genericName = "Web Debugging Proxy";
    icon = "charles-proxy";
    mimeTypes = [
      "application/x-charles-savedsession"
      "application/x-charles-savedsession+xml"
      "application/x-charles-savedsession+json"
      "application/har+json"
      "application/vnd.tcpdump.pcap"
      "application/x-charles-trace"
    ];
    name = "Charles";
    startupNotify = true;
  };
in
stdenv.mkDerivation {
  pname = "charles";
  inherit version;

  src = fetchurl {
    url = "https://www.charlesproxy.com/assets/release/${version}/charles-proxy-${version}_x86_64.tar.gz";
    curlOptsList = [
      "--user-agent"
      "Mozilla/5.0"
    ];
    hash = "sha256-1S+/0uDQ0maSfOAkvN9vkECNChlNQBAehU/fG98iwTg=";
  };

  passthru.updateScript = ./update.py;

  nativeBuildInputs = [ makeWrapper ];

  installPhase = ''
    runHook preInstall

    makeWrapper ${jdk}/bin/java $out/bin/charles \
      --prefix LD_LIBRARY_PATH : ${lib.escapeShellArg libPath} \
      --add-flags "${jvmFlags} -Dcharles.config='~/.charles.config' -Djava.library.path='$out/share/java' --add-opens java.base/sun.security.ssl=com.charlesproxy --add-opens java.desktop/java.awt.event=com.charlesproxy --add-opens java.base/java.io=com.charlesproxy --add-modules com.jthemedetector,com.formdev.flatlaf --enable-native-access=${nativeAccessModules} --module-path '$out/share/java' -m com.charlesproxy"

    for fn in lib/*.jar; do
      install -D -m644 $fn $out/share/java/$(basename $fn)
    done

    mkdir -p $out/share/applications
    ln -s ${desktopItem}/share/applications/* $out/share/applications/

    mkdir -p $out/share/icons
    cp -r icon $out/share/icons/hicolor

    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    if grep -Fq '$out' "$out/bin/charles"; then
      echo "charles wrapper contains unexpanded \$out" >&2
      exit 1
    fi
    if ! grep -Fq -- "-Djava.library.path='$out/share/java'" "$out/bin/charles"; then
      echo "charles wrapper missing expanded -Djava.library.path" >&2
      exit 1
    fi
    if ! grep -Fq -- "--module-path '$out/share/java'" "$out/bin/charles"; then
      echo "charles wrapper missing expanded --module-path" >&2
      exit 1
    fi
    if ! grep -Fq -- "--enable-native-access=${nativeAccessModules}" "$out/bin/charles"; then
      echo "charles wrapper missing --enable-native-access=${nativeAccessModules}" >&2
      exit 1
    fi
    # Invoke java directly with a small heap so checking startup does not pre-touch 8GB.
    check_home=$(mktemp -d)
    version_err="$check_home/version.err"
    version_out=$(
      HOME="$check_home" \
        ${jdk}/bin/java \
        -Xmx256M \
        -Djava.library.path="$out/share/java" \
        --add-opens java.base/sun.security.ssl=com.charlesproxy \
        --add-opens java.desktop/java.awt.event=com.charlesproxy \
        --add-opens java.base/java.io=com.charlesproxy \
        --add-modules com.jthemedetector,com.formdev.flatlaf \
        --enable-native-access=${nativeAccessModules} \
        --module-path "$out/share/java" \
        -m com.charlesproxy --version 2>"$version_err"
    ) || {
      echo "charles --version failed:" >&2
      cat "$version_err" >&2
      exit 1
    }
    if [[ "$version_out" != "Charles Proxy ${version}" ]]; then
      echo "unexpected charles --version output: $version_out" >&2
      exit 1
    fi
    if grep -Fq 'Unknown module' "$version_err" || grep -Fq 'restricted method' "$version_err"; then
      echo "unexpected native access warning from charles --version:" >&2
      cat "$version_err" >&2
      exit 1
    fi
    # A JDK refuses to start on a flag it dropped, so pass the wrapper's flags with a small heap.
    ${jdk}/bin/java ${jvmFlags} \
      -Xms64M -Xmx256M -XX:SoftMaxHeapSize=256M -XX:-AlwaysPreTouch \
      -Xlog:disable -version
    # Exercise native-access callers directly to catch JEP 472 warnings on JDK 25.
    cat > "$check_home/NativeAccessCheck.java" <<'EOF'
    import com.formdev.flatlaf.ui.FlatNativeLinuxLibrary;
    import com.github.luben.zstd.Zstd;
    import com.sun.jna.Native;

    public class NativeAccessCheck {
        public static void main(String[] args) {
            try {
                FlatNativeLinuxLibrary.isLoaded();
            } catch (Throwable ignored) {
            }
            try {
                int ignored = Native.POINTER_SIZE;
            } catch (Throwable ignored) {
            }
            try {
                Zstd.compress(new byte[] {1});
            } catch (Throwable ignored) {
            }
        }
    }
    EOF
    native_err="$check_home/native.err"
    ${jdk}/bin/java \
      -Xmx256M \
      -Djava.library.path="$out/share/java" \
      --add-modules com.formdev.flatlaf,com.sun.jna,com.github.luben.zstd_jni \
      --enable-native-access=${nativeAccessModules} \
      --module-path "$out/share/java" \
      "$check_home/NativeAccessCheck.java" >/dev/null 2>"$native_err" || {
      echo "NativeAccessCheck.java failed:" >&2
      cat "$native_err" >&2
      exit 1
    }
    if grep -Fq 'restricted method' "$native_err" || grep -Fq 'Unknown module' "$native_err"; then
      echo "unexpected native access warning:" >&2
      cat "$native_err" >&2
      exit 1
    fi
    runHook postInstallCheck
  '';

  meta = {
    description = "Web Debugging Proxy";
    homepage = "https://www.charlesproxy.com/";
    maintainers = with lib.maintainers; [
      kalbasit
      kashw2
    ];
    sourceProvenance = with lib.sourceTypes; [ binaryBytecode ];
    license = lib.licenses.unfree;
    mainProgram = "charles";
    platforms = [ "x86_64-linux" ];
  };
}
