# s6-linux-init's generated init directory, for ./default.nix.
{ pkgs, lib }:
let
  s6Pkgs = pkgs.callPackage ../../../pkgs/s6 { };
in
rec {
  # where the tree is placed at boot; baked into its scripts. Not under /run, which
  # s6-linux-init mounts over.
  base = "/s6-linux-init";

  # Fifos the maker creates, which cannot be stored in the Nix store. harmonix-init creates them
  # at boot. The build fails if the maker creates any others.
  fifos = [
    "run-image/service/s6-svscan-log/fifo"
    "run-image/service/s6-linux-init-shutdownd/fifo"
  ];

  # `skeleton`: rc.init, runlevel, rc.shutdown and rc.shutdown.final, installed in place of the
  # maker's examples. `path`: packages on the tree's PATH. `services`: more services s6-svscan
  # starts at boot, as name -> run script.
  #
  # fakeroot because the maker calls chown, which fails in the sandbox (reported as "unable to
  # mkdir").
  treeFor =
    {
      skeleton,
      path,
      services ? { },
    }:
    pkgs.runCommand "s6-linux-init-tree"
      {
        nativeBuildInputs = [
          s6Pkgs.s6-linux-init
          pkgs.fakeroot
        ];
      }
      ''
        fakeroot bash -c '
          s6-linux-init-maker \
            -c ${base} \
            -p ${lib.makeBinPath path} \
            -f ${skeleton} \
            -1 \
            -n \
            -u root \
            "$TMPDIR/gen"

          ${lib.concatMapStringsSep "\n          " (f: ''rm -f "$TMPDIR/gen/${f}"'') fifos}

          left=$(find "$TMPDIR/gen" -type p -printf "%P\n")
          if [ -n "$left" ]; then
            echo "s6-linux-init-maker made fifos this module does not name:" >&2
            echo "$left" >&2
            echo "add them to fifos in modules/init/s6-linux-init/tree.nix" >&2
            exit 1
          fi

          ${lib.concatStrings (
            lib.mapAttrsToList (name: run: ''
              mkdir -p "$TMPDIR/gen/run-image/service/${name}"
              ln -s ${run} "$TMPDIR/gen/run-image/service/${name}/run"
            '') services
          )}

          cp -a "$TMPDIR/gen" $out
        '
      '';

  # providers.services.initPaths entries that place `tree` at boot
  initPathsFor =
    tree:
    {
      # writable: s6 writes into run-image
      ${base}.copy = {
        from = tree;
        writable = true;
      };
    }
    // lib.genAttrs' fifos (f: lib.nameValuePair "${base}/${f}" { fifo.mode = 384; }); # 0600, as the maker makes them

  # the maker's commands, run from the copied tree, whose fifo they use
  shutdownCommands = {
    poweroff = "${base}/bin/poweroff";
    reboot = "${base}/bin/reboot";
    halt = "${base}/bin/halt";
  };
}
