_:
let
  body = {
    environment.etc = {
      "cloudflare-r2/README".text = ''
        Cloudflare R2 quickstart files (examples)

        This directory contains sample configuration for rclone against R2
        (S3-compatible). Do not store secrets here.

        Where programs.rclone.extended is enabled, ~/.config/rclone/rclone.conf
        already has an r2 remote and is rewritten at each activation. Put other
        remotes in a separate file and use it with: rclone --config <file>

        Runtime credentials are rendered from secrets/r2.yaml to:
          /run/secrets/r2/credentials.env
        This file is owner-readable. Export its variables to the shell with:
          set -a; . /run/secrets/r2/credentials.env; set +a

        R2 Docs: https://developers.cloudflare.com/r2/
      '';

      "cloudflare-r2/rclone.conf.example".text = ''
        [r2]
        type = s3
        provider = Cloudflare
        endpoint = https://<ACCOUNT_ID>.r2.cloudflarestorage.com

        # Recommended: provide credentials via env at runtime
        # export AWS_ACCESS_KEY_ID=...
        # export AWS_SECRET_ACCESS_KEY=...
        env_auth = true
        # Alternatively remove env_auth and place in a separate file for rclone --config:
        # access_key_id = <ACCESS_KEY_ID>
        # secret_access_key = <SECRET_ACCESS_KEY>
      '';
    };
  };
in
{
  flake.nixosModules.hosts-common.imports = [ body ];
}
