# Cloudflare Containers Nix images

Cloudflare Containers runs OCI images built by nixpkgs `dockerTools`, with no Dockerfile and no Docker daemon in the build.
The registry and the runtime treat such an image like any other `linux/amd64` image.

## Build

`dockerTools.buildLayeredImage` writes an image tarball to the store, with store paths spread across layers.
`contents` links each listed package into the image root, and `config` takes the OCI keys.

```nix
# image.nix
{
  pkgs ? import (builtins.getFlake "nixpkgs") { system = "x86_64-linux"; },
}:
let
  www = pkgs.writeTextFile {
    name = "probe-www";
    destination = "/cgi-bin/info";
    executable = true;
    text = ''
      #!${pkgs.busybox}/bin/sh
      echo "Content-Type: text/plain"
      echo
      echo "nproc=$(${pkgs.busybox}/bin/nproc)"
    '';
  };
in
pkgs.dockerTools.buildLayeredImage {
  name = "my-image";
  tag = "1";
  contents = [ pkgs.busybox ];
  config = {
    Cmd = [ "${pkgs.busybox}/bin/httpd" "-f" "-p" "8080" "-h" "${www}" ];
    ExposedPorts."8080/tcp" = { };
  };
}
```

The listening port matches the one the Worker reaches through `getTcpPort()` or `defaultPort`.
A `Cmd` that names store paths keeps working when `contents` omits the package.
The image carries no shell, CA bundle, or `/tmp` unless `contents` or `extraCommands` adds them.
A PID 1 without a SIGTERM handler, such as busybox `httpd`, ignores SIGTERM until the runtime kills it ([shutdown](./shutdown.md)).

Build the tarball:

```sh
nix build --impure -f image.nix -o result-image
```

## Local check

Run the image under Podman before pushing it:

```sh
podman load -i result-image
podman run -d --rm --name probe -p 127.0.0.1:18080:8080 localhost/my-image:1
curl -s http://127.0.0.1:18080/cgi-bin/info
podman rm -f probe
```

## Push

Push with Podman, using a temporary registry credential from Wrangler:

```sh
creds=$(wrangler containers registries credentials registry.cloudflare.com --push --json)
jq -r .password <<<"$creds" | podman login registry.cloudflare.com \
  --username "$(jq -r .username <<<"$creds")" --password-stdin
podman push --digestfile digest localhost/my-image:1 \
  docker://registry.cloudflare.com/<account-id>/my-image:1
```

`digest` holds the manifest digest the registry stored.

## Reference

Pin the image by digest in the container's `images` map:

```jsonc
{
  "containers": [
    {
      "class_name": "Probe",
      "scheduling_policy": "durable_object",
      "images": {
        "probe": {
          "image": "registry.cloudflare.com/<account-id>/my-image@sha256:<digest>",
        },
      },
    },
  ],
}
```

The Durable Object starts it as `this.ctx.container.images.probe`.

`https://nixos.org/manual/nixpkgs/stable/#sec-pkgs-dockerTools`
