{
  flake.lib.security.usbguard.baseRules = ''
    # Baseline: deny all devices. Hosts must explicitly enumerate allowed interfaces.
  '';
}
