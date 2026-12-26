# A providers.init implementation backed by s6-linux-init. PID 1 is s6-svscan, and rc.init starts
# the service manager once it is up.
#
# It runs any service manager that offers providers.services.pid1.hosted. harmonix-rc is imported
# with it and is the default; the s6-rc backend defaults to this init.
{
  config,
  pkgs,
  lib,
  ...
}:
let
  s6Pkgs = pkgs.callPackage ../../../pkgs/s6 { };
  cfg = config.init.s6-linux-init;
  rc = import ../../providers/init/hosted.nix { inherit config pkgs lib; };
  initLib = import ./tree.nix { inherit pkgs lib; };

  skeleton = pkgs.runCommand "s6-linux-init-hosted-skeleton" { } ''
    mkdir -p $out

    # s6-linux-init runs this once s6-svscan is up, and waits for nothing
    cat > $out/rc.init <<'EOF'
    #!${pkgs.runtimeShell}
    exec ${cfg.rcInit}
    EOF

    # there are no runlevels
    printf '#!%s\n' ${pkgs.runtimeShell} > $out/runlevel

    # The maker's -1 puts this on the console as well as in the catch-all log.
    cat > $out/rc.shutdown <<'EOF'
    #!${pkgs.runtimeShell}
    ${cfg.rcShutdown}
    EOF

    printf '#!%s\n' ${pkgs.runtimeShell} > $out/rc.shutdown.final

    chmod +x $out/*
  '';

  tree = initLib.treeFor {
    inherit skeleton;
    path = [
      pkgs.coreutils
      s6Pkgs.s6
    ];
  };
in
{
  imports = [ ../harmonix-rc ];

  options.init.s6-linux-init = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      example = true;
      description = ''
        Whether to boot s6-linux-init as PID 1, running the service manager from its rc.init.
        Sets {option}`providers.init.backend` to `s6-linux-init`, and
        {option}`providers.services.backend` to `harmonix-rc`, by default.
      '';
    };

    rcInit = lib.mkOption {
      type = lib.types.str;
      internal = true;
      default = rc.hosted.child;
      description = "Command rc.init runs once s6-svscan is up.";
    };

    rcShutdown = lib.mkOption {
      type = lib.types.str;
      internal = true;
      default = rc.hosted.stop;
      description = "Command rc.shutdown runs before s6-linux-init ends every process.";
    };
  };

  options.providers.init.backend = lib.mkOption {
    type = lib.types.enum [ "s6-linux-init" ];
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.enable {
      providers.init.backend = lib.mkDefault "s6-linux-init";
      # below mkDefault, so another service manager's `enable` wins
      providers.services.backend = lib.mkOverride 1100 "harmonix-rc";
    })

    (lib.mkIf (config.providers.init.backend == "s6-linux-init") {
      assertions = [ rc.assertion ];

      providers.init.exec = [ "${initLib.base}/bin/init" ];

      providers.services.initPaths =
        initLib.initPathsFor tree
        # s6-linux-init mounts none of these
        // lib.getAttrs [
          "/sys/fs/cgroup"
          "/dev/pts"
          "/dev/shm"
          "/dev/mqueue"
        ] (import ../../providers/services/init-paths.nix { inherit config; });

      providers.init.shutdownCommands = initLib.shutdownCommands;
    })
  ];
}
