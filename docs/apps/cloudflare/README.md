# Cloudflare

Cloudflare software on the fleet and the NixOS configuration that connects a host to it.

## Zero Trust

| Topic                             | Purpose                                |
| --------------------------------- | -------------------------------------- |
| [WARP](./warp/README.md)          | Enroll fleet hosts with service tokens |
| [warp-devices](./warp/devices.md) | List devices and their history         |

## NixOS samples

| Sample                                              | Purpose                                 |
| --------------------------------------------------- | --------------------------------------- |
| [ACME DNS-01](./acme-cloudflare-sample.md)          | Configure ACME certificates with DNS-01 |
| [Cloudflare Tunnel](./cloudflared-tunnel-sample.md) | Configure `cloudflared` ingress locally |

Source: [Cloudflare developer documentation](https://developers.cloudflare.com/).
