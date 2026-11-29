# Moonlight on Windows

A Windows device on the [Cloudflare Mesh](../apps/cloudflare/warp/README.md) or the `win11` guest on Songbird connects to [Sunshine](sunshine.md) through Moonlight.
mDNS discovery does not cross the WARP tunnel or the isolated VM bridge, so Moonlight adds the host by address once.

## Install and pair

Precondition: the device reaches the host over WARP Mesh, or runs inside the `win11` guest with its `host:sunshine` link active.

1. On Songbird, print the address for the client:

   ```sh
   getent hosts songbird.internal
   ```

   For the `win11` guest, use the `desktop` network gateway address from `modules/workloads/networks.nix`.

2. On the Windows device, test that the Sunshine pairing port answers:

   ```powershell
   Test-NetConnection <host-address> -Port 47989
   ```

   `TcpTestSucceeded : False` means WARP is off, the Gateway rule blocks the device, or the host desktop session is not signed in.

3. Install Moonlight with winget, or install from GitHub releases with SHA-256 verification when winget is absent (such as on `win11`):

   ```powershell
   winget install --id MoonlightGameStreamingProject.Moonlight -e --accept-source-agreements --accept-package-agreements
   ```

   ```powershell
   $ProgressPreference = 'SilentlyContinue'
   $rel = Invoke-RestMethod -Uri 'https://api.github.com/repos/moonlight-stream/moonlight-qt/releases/latest' -Headers @{'User-Agent'='PowerShell'}
   $asset = $rel.assets | Where-Object { $_.name -like 'MoonlightSetup-*.exe' } | Select-Object -First 1
   $out = Join-Path $env:TEMP $asset.name
   Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $out
   if ("sha256:$((Get-FileHash $out -Algorithm SHA256).Hash.ToLowerInvariant())" -eq $asset.digest.ToLowerInvariant()) {
     Start-Process $out -ArgumentList '/S' -Wait
   } else { Write-Error "digest mismatch: $out" }
   ```

4. Open Moonlight, click Add PC, enter `<host-address>`, select the host to display a PIN, and enter that PIN in Sunshine's Web UI at `https://localhost:47990/pin` on Songbird.

Verification: Moonlight lists the host without a lock icon and opens the remote desktop stream.

## Codec and stream settings

1. Open Moonlight Settings and set Video Codec to `HEVC (H.265)` (or `Automatic`).
   Hardware H.265 decode runs on modern Windows GPUs and gives higher detail per bit over the WARP tunnel than H.264.
   Clients without HEVC hardware decode, such as the `win11` VM without GPU passthrough, fall back to software decode or H.264.

2. Enable `YUV 4:4:4` under Advanced Settings when the client GPU supports HEVC 4:4:4 decode for sharper desktop text.

3. Match resolution and frame rate to the client window and keep Pacing set to `Lowest Latency`.

Verification: the Moonlight performance overlay (`Ctrl+Alt+Shift+S`) reports active HEVC streaming with low packet loss.

[Moonlight documentation](https://github.com/moonlight-stream/moonlight-docs/wiki)
