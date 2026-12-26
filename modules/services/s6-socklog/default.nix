{
  config,
  options,
  pkgs,
  lib,
  ...
}:
let
  s6Pkgs = pkgs.callPackage ../../../pkgs/s6 { };
  cfg = config.services.s6-socklog;
in
{
  options.services.s6-socklog = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Whether to run [s6-socklog](https://skarnet.org/software/s6/s6-socklog.html) as the
        syslog daemon. It prints what programs send to `/dev/log`, so the messages go wherever
        the `syslogd` unit's output goes, for example through `services.s6-log`. It runs as the
        `log` account.
      '';
    };

    package = lib.mkOption {
      type = lib.types.package;
      default = s6Pkgs.s6;
      defaultText = lib.literalExpression "(pkgs.callPackage ../../../pkgs/s6 { }).s6";
      description = ''
        The package to use for `s6-socklog`.
      '';
    };
  };

  options.providers.logging.syslog.backend = lib.mkOption {
    type = lib.types.enum [ "s6-socklog" ];
  };

  config = lib.mkIf cfg.enable (
    # sysklogd provides `syslogd` too. Off where its module is imported, as rsyslog does, and no
    # error where it is not.
    lib.optionalAttrs (options.services ? sysklogd) { services.sysklogd.enable = false; }
    // {
      providers.logging.syslog.backend = "s6-socklog";

      providers.services.units.syslogd = {
        description = "system logging daemon";

        type.service = {
          # binds /dev/log as root, then drops to the log account
          command = "${lib.getExe' cfg.package "s6-envuidgid"} log ${lib.getExe' cfg.package "s6-socklog"} -U";

          # ready once it listens on /dev/log. A datagram socket, so the path, not a connect.
          readiness.waitFor.path.path = "/dev/log";
        };

        # its output is the syslog messages, so it is logged like any unit's - unless units log
        # to syslog, which would send each message back to itself
        log = !config.providers.logging.lib.unitsToSyslog;

        # The unit is `syslogd`, as for sysklogd and rsyslog, so enabling two conflicts. The
        # device manager first, for /dev.
        requires = config.providers.devices.lib.upTo "coldplugged";
      };

      users.users.log = {
        description = "logging";
        group = "log";
        home = "/var/empty";
        isSystemUser = true;
      };

      users.groups.log = { };
    }
  );
}
