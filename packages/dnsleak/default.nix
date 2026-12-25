{
  lib,
  writeShellApplication,
  coreutils,
  curl,
  gnused,
  jq,
  systemd,
}:

writeShellApplication {
  name = "dnsleak";

  runtimeInputs = [
    coreutils
    curl
    gnused
    jq
    systemd
  ];

  text = /* bash */ ''
    # Exit codes. A command failing under errexit exits 1, so 1 cannot mean a leak.
    no_leak=0
    unknown=1
    leak=2

    # Answers with the IPv4 address of the resolver that asked for it.
    probe=whoami.ipv4.akahelp.net

    verdict() {
      printf '\nVerdict: %s\n' "$2"
      echo "Covers public names looked up through systemd-resolved. Browser DoH, the qBittorrent"
      echo "namespace, VMs and programs that read /etc/resolv.conf themselves can differ."
      exit "$1"
    }

    # A proxy from the environment or ~/.curlrc would describe its own path, not this host's.
    fetch() {
      curl -q --noproxy '*' -fsS --max-time 10 "https://www.cloudflare.com/$1"
    }

    # Prints "cloudflare" or "other" for a public address, and fails on anything else.
    owner_of() {
      jq -nre --arg ip "$1" --arg ranges "$2" '
        def num: split(".") | map(tonumber | if . > 255 then error("bad octet") else . end)
          | reduce .[] as $octet (0; . * 256 + $octet);
        def within($cidr): ($cidr | split("/")) as [$net, $bits]
          | pow(2; 32 - ($bits | tonumber)) as $size
          | (num / $size | floor) == ($net | num / $size | floor);
        def within_any($cidrs): . as $addr | any($cidrs[]; . as $cidr | $addr | within($cidr));
        ($ranges | split("\n") | map(select(. != ""))) as $cloudflare
        | if ($cloudflare | length) == 0
            or any($cloudflare[]; test("^[0-9]{1,3}([.][0-9]{1,3}){3}/([89]|[12][0-9]|3[0-2])$") | not)
          then error("unexpected range list") else . end
        | $ip
        | if within_any(["0.0.0.0/8", "10.0.0.0/8", "100.64.0.0/10", "127.0.0.0/8", "169.254.0.0/16",
            "172.16.0.0/12", "192.168.0.0/16", "224.0.0.0/3"]) then error("not a public address")
          elif within_any($cloudflare) then "cloudflare" else "other" end
      '
    }

    # resolved sends a name to the scopes with the longest matching domain, so the
    # WARP proxy gets every name only if it holds "." and no other server has a domain.
    route=$(timeout 10 resolvectl status --json=short | jq -re '
      def warp: all(.servers[]; .addressString | IN("127.0.2.2", "127.0.2.3"));
      map(select((.servers // []) != [] and (.searchDomains // []) != [])) as $routes
      | ($routes | map(select(warp | not))) as $others
      | any($routes[] | select(warp) | .searchDomains[]; .name == ".") as $all_names
      | if $others != [] then
          $others | map("names under \([.searchDomains[].name] | join(" ")) go to \(.ifname // .delegate // "global") servers")
          | join(", ")
          | if any($others[].searchDomains[]; .name == ".") or ($all_names | not) then . else "only " + . end
        elif $all_names then "warp"
        else "no route to the WARP proxy" end
    ') || route="unreadable"
    if [[ $route == warp ]]; then
      echo "Route:    systemd-resolved sends every name to the WARP proxy"
    else
      echo "Route:    $route"
    fi

    # Uncached, or a lookup made before a route change could answer.
    resolver=$(timeout 20 resolvectl query --cache=no --type=TXT --json=short "$probe" \
      | jq -rse 'map(select(.items[0] == "ns").items[1])
          | if length == 1 then .[0] else empty end
          | select(test("^[0-9]{1,3}([.][0-9]{1,3}){3}$"))') || resolver=""
    echo "Resolver: ''${resolver:-no usable answer from $probe}"

    trace=$(fetch cdn-cgi/trace) || trace=""
    warp=$(sed -n 's/^warp=//p' <<<"$trace")
    gateway=$(sed -n 's/^gateway=//p' <<<"$trace")
    echo "WARP:     warp=''${warp:-?} gateway=''${gateway:-?}"

    case $warp in
      on | plus) ;;
      off) verdict "$unknown" "could not tell: WARP is off, so there is no tunnel to judge against." ;;
      *) verdict "$unknown" "could not tell: the Cloudflare trace did not say whether WARP is on." ;;
    esac
    if [[ -z $resolver ]]; then
      verdict "$unknown" "could not tell: the resolver probe failed."
    fi

    # Gateway resolves through 1.1.1.1, whose queries come from these ranges.
    if ! ranges=$(fetch ips-v4) || ! owner=$(owner_of "$resolver" "$ranges"); then
      verdict "$unknown" "could not tell whether $resolver belongs to Cloudflare."
    fi

    # Neither half is proof alone: a router forwarding to 1.1.1.1 shows a Cloudflare
    # address too, and the published ranges may miss one of Cloudflare's own.
    case $route/$owner in
      warp/cloudflare)
        verdict "$no_leak" "no leak seen: lookups go to the WARP proxy, and a Cloudflare resolver answered the probe." ;;
      warp/other)
        verdict "$unknown" "could not tell: lookups go to the WARP proxy, but $resolver is outside Cloudflare's published ranges." ;;
      only\ */*)
        verdict "$unknown" "could not tell for every name: $route, and the rest to the WARP proxy." ;;
      unreadable/*)
        verdict "$unknown" "could not tell: systemd-resolved did not report where it sends lookups." ;;
      */cloudflare)
        verdict "$unknown" "could not tell: a Cloudflare resolver answered, but lookups can bypass the WARP proxy." ;;
      *)
        verdict "$leak" "leak: lookups can bypass the WARP proxy, and $resolver, outside Cloudflare's published ranges, answered the probe." ;;
    esac
  '';

  meta = {
    description = "Check whether DNS lookups leave through a resolver other than Cloudflare WARP's";
    homepage = "https://github.com/Bad3r/nixos";
    license = lib.licenses.mit;
    mainProgram = "dnsleak";
    platforms = lib.platforms.linux;
  };
}
