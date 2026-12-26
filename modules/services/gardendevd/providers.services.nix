# gardendevd as a providers.services unit. Coldplug and settle are in providers.devices.nix.
{
  config,
  pkgs,
  lib,
  ...
}:
let
  cfg = config.services.gardendevd;
in
{
  config = lib.mkIf cfg.enable {
    providers.services.units.gardendevd = {
      description = "device event daemon (gardendevd)";

      # rule helpers are run by name
      inherit (cfg) path;

      # Coldplug must wait until gardendevd listens on the netlink, which it does only after
      # loading every rule.
      type.service = import ../../providers/services/s6-emulation.nix { inherit pkgs lib; } {
        supported = config.providers.services.supportedFeatures.readiness;
        file = "/run/gardendevd.ready";
        bin = "${pkgs.coreutils}/bin/";
        command = "${cfg.package}/bin/gardendevd " + lib.escapeShellArgs cfg.extraArgs;
      };
    };
  };
}
