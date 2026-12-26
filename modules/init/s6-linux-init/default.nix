# A providers.init implementation backed by s6-linux-init. PID 1 is s6-svscan, and the service
# manager runs as one s6 service under it.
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
  rc = import ../../providers/init/hosted.nix { inherit config pkgs lib; };
  initLib = import ./tree.nix { inherit pkgs lib; };

  # the service that runs the service manager, in s6-svscan's scan directory
  service = "service-manager";

  skeleton = pkgs.runCommand "s6-linux-init-hosted-skeleton" { } ''
    mkdir -p $out

    # nothing to do: s6-svscan starts the service manager as a service
    printf '#!%s\n' ${pkgs.runtimeShell} > $out/rc.init

    # there are no runlevels
    printf '#!%s\n' ${pkgs.runtimeShell} > $out/runlevel

    # Stop the service manager's units and run the shutdown units. -O first, so the service
    # manager is not restarted once s6-linux-init kills everything.
    cat > $out/rc.shutdown <<'EOF'
    #!${pkgs.runtimeShell}
    exec >/dev/console 2>&1
    ${lib.getExe' s6Pkgs.s6 "s6-svc"} -O /run/service/${service}
    ${rc.hosted.stop}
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
    # Run once, as other inits do: a restarted service manager would start every unit again
    # beside the old ones.
    services.${service} = pkgs.writeShellScript "${service}-run" ''
      exec 2>&1
      ${lib.getExe' s6Pkgs.s6 "s6-svc"} -O .
      exec ${rc.hosted.child}
    '';
  };
in
{
  imports = [ ../harmonix-rc ];

  options.init.s6-linux-init.enable = lib.mkOption {
    type = lib.types.bool;
    default = false;
    example = true;
    description = ''
      Whether to boot s6-linux-init as PID 1, running the service manager as an s6 service. Sets
      {option}`providers.init.backend` to `s6-linux-init`, and
      {option}`providers.services.backend` to `harmonix-rc`, by default.
    '';
  };

  options.providers.init.backend = lib.mkOption {
    type = lib.types.enum [ "s6-linux-init" ];
  };

  config = lib.mkMerge [
    (lib.mkIf config.init.s6-linux-init.enable {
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
