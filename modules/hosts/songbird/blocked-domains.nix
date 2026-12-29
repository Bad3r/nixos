_: {
  configurations.nixos.songbird.module.networking.blockedDomains = [
    # Datadog: every site in https://docs.datadoghq.com/getting_started/site/.
    # Browser intake hosts are separate domains such as
    # browser-intake-us5-datadoghq.com, which the `*-` entries cover.
    "datadoghq.com"
    "*-datadoghq.com"
    "datadoghq.eu"
    "*-datadoghq.eu"
    "ddog-gov.com"
    "*-ddog-gov.com"
    # Staging site in the browser SDK (packages/js-core/src/transport/intakeSites.ts).
    "datad0g.com"
    "*-datad0g.com"
    # Browser SDK CDN.
    "datadoghq-browser-agent.com"
    # Redirect to datadoghq.com.
    "datadog.com"
    "dtdg.co"

    # Sentry: https://docs.sentry.io/security-legal-pii/security/ip-ranges/
    # and the loader CDN in https://docs.sentry.io/platforms/javascript/install/loader/.
    "sentry.io"
    "getsentry.com"
    "sentry-cdn.com"
    "sentry.dev"
  ];
}
