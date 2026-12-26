# providers.devices: the device manager (udev, gardendevd, mdevd, keventd, or none).
{
  config,
  pkgs,
  lib,
  ...
}:
let
  cfg = config.providers.devices;

  command = with lib.types; nullOr (either str path);

  # in boot order; a stage with a null command has no unit
  stages = [
    {
      stage = "daemon";
      unit = cfg.daemon;
      present = cfg.daemon != null;
    }
    {
      stage = "coldplugged";
      unit = "devices-coldplugged";
      present = cfg.coldplug != null;
    }
    {
      stage = "settled";
      unit = "devices-settled";
      present = cfg.settle != null;
    }
  ];

  # Latest present stage up to `stage`. A null stage can be covered by an earlier one:
  # mdevd's coldplug waits for the queue, so on mdevd "settled" is the coldplug.
  upTo =
    stage:
    let
      index =
        lib.lists.findFirstIndex (s: s.stage == stage)
          (throw "providers.devices.lib.upTo: no stage `${stage}`; one of daemon, coldplugged, settled")
          stages;
      had = lib.filter (s: s.present) (lib.take (index + 1) stages);
    in
    map (s: s.unit) (lib.take 1 (lib.reverseList had));

  # libraries that link a libudev, rebuilt against cfg.libudev wherever a package takes one
  libudevUsers = [
    "libgudev"
    "libusb1"
    "libcamera"
    "libinput"
    "libwacom"
    "libmtp"
  ];

  # Tests are skipped: they run under umockdev, which mocks systemd's libudev.
  withLibudev =
    pkg:
    if cfg.libudev == null || !(pkg ? override) then
      pkg
    else
      (pkg.override (
        lib.intersectAttrs (lib.functionArgs pkg.override) (
          {
            udev = cfg.libudev;
            eudev = cfg.libudev;
          }
          // lib.genAttrs libudevUsers (name: withLibudev pkgs.${name})
        )
      )).overrideAttrs
        { doCheck = false; };

  match = {
    subsystem = lib.mkOption {
      type = with lib.types; nullOr str;
      default = null;
      example = "backlight";
      description = "Device subsystem, matched exactly.";
    };

    kernel = lib.mkOption {
      type = with lib.types; nullOr str;
      default = null;
      example = "i2c-[0-9]*";
      description = ''
        Kernel device name, as a glob (`*`, `?`, `[...]`, `[!...]`).

        Use the name only, without a directory: `tun`, not `net/tun`.
      '';
    };

    devtype = lib.mkOption {
      type = with lib.types; nullOr str;
      default = null;
      example = "usb_device";
      description = "Device `DEVTYPE`, matched exactly.";
    };
  };

  fallback = lib.mkOption {
    type = lib.types.bool;
    default = false;
    description = ''
      Whether this entry applies only to device managers that do not read udev rules, because a
      udev-format equivalent already exists.
    '';
  };

  entry =
    extra:
    lib.types.submodule {
      options = {
        match = lib.mkOption {
          type = lib.types.submodule { options = match; };
          default = { };
          description = "Devices this entry applies to. All fields that are set must match. At least one must be set.";
        };

        inherit fallback;
      }
      // extra;
    };

  entries =
    lib.concatMap
      (
        kind:
        lib.mapAttrsToList (name: e: {
          name = "${kind}.${name}";
          inherit (e) match;
        }) cfg.rules.${kind}
      )
      [
        "nodes"
        "attributes"
        "actions"
      ];

  emptyMatch = e: e.match.subsystem == null && e.match.kernel == null && e.match.devtype == null;

  udevMatch =
    m:
    lib.optional (m.subsystem != null) ''SUBSYSTEM=="${m.subsystem}"''
    ++ lib.optional (m.kernel != null) ''KERNEL=="${m.kernel}"''
    ++ lib.optional (m.devtype != null) ''ENV{DEVTYPE}=="${m.devtype}"'';

  udevLine = parts: lib.concatStringsSep ", " parts;

  udevAction = {
    add = [ ''ACTION=="add"'' ];
    remove = [ ''ACTION=="remove"'' ];
    any = [ ];
  };

  live = lib.filterAttrs (_: e: !e.fallback);

  udevText = lib.concatLines (
    lib.mapAttrsToList (
      _: n:
      udevLine (
        udevMatch n.match
        ++ [
          ''OWNER="${n.owner}"''
          ''GROUP="${n.group}"''
          ''MODE="${n.mode}"''
        ]
        ++ map (t: ''TAG+="${t}"'') n.tags
        ++ lib.optional (n.staticNode != null) ''OPTIONS+="static_node=${n.staticNode}"''
      )
    ) (live cfg.rules.nodes)
    ++ lib.mapAttrsToList (
      _: a:
      udevLine (
        udevAction.add
        ++ udevMatch a.match
        ++ [
          ''RUN+="${lib.getExe' pkgs.coreutils "chgrp"} ${a.group} /sys%p/${a.attribute}"''
          ''RUN+="${lib.getExe' pkgs.coreutils "chmod"} ${a.mode} /sys%p/${a.attribute}"''
        ]
      )
    ) (live cfg.rules.attributes)
    ++ lib.mapAttrsToList (
      _: a: udevLine (udevAction.${a.on} ++ udevMatch a.match ++ [ ''RUN+="${a.command}"'' ])
    ) (live cfg.rules.actions)
  );

  udevRules = lib.optional (udevText != "") (
    # before 73-seat-late.rules, which applies uaccess ACLs
    pkgs.writeTextDir "lib/udev/rules.d/70-providers-devices.rules" udevText
  );
in
{
  imports = [
    # here rather than in the udev module, so it exists without udev imported
    (lib.mkAliasOptionModule
      [ "services" "udev" "packages" ]
      [ "providers" "devices" "rules" "packages" ]
    )
  ];

  options.providers.devices = {
    backend = lib.mkOption {
      type = lib.types.enum [ "none" ];
      default = "none";
      description = ''
        The selected module which should implement functionality for the
        {option}`providers.devices` contract.
      '';
    };

    libudev = lib.mkOption {
      type = with lib.types; nullOr package;
      default = null;
      description = ''
        libudev implementation that software using the device manager is built against. `null`
        means the nixpkgs default.
      '';
    };

    readsUdevRules = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Whether the device manager reads udev-format rules, including
        {option}`providers.devices.rules.packages`.
      '';
    };

    forwardEvents = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Whether libudev clients need device events forwarded after the device manager has
        handled them.
      '';
    };

    daemon = lib.mkOption {
      type = with lib.types; nullOr str;
      default = null;
      example = "mdevd";
      description = "Name of the {option}`providers.services.units` unit that runs the device manager.";
    };

    coldplug = lib.mkOption {
      type = command;
      default = null;
      description = ''
        Command that queues an `add` event for every device present at boot. It becomes the
        `devices-coldplugged` unit.

        Set to `null` if the daemon does this itself.
      '';
    };

    settle = lib.mkOption {
      type = command;
      default = null;
      description = ''
        Command that returns once all queued events are handled. It becomes the
        `devices-settled` unit.

        Set to `null` if the coldplug command already waits, or if the device manager cannot
        report this.
      '';
    };

    initrdSettled = lib.mkOption {
      type = with lib.types; listOf str;
      default = [ ];
      description = "The initrd units ready once devices have settled, for `requires`.";
    };

    lib = lib.mkOption {
      readOnly = true;
      type = lib.types.raw;
      default = { inherit upTo withLibudev; };
      description = ''
        `upTo stage`: the unit for the latest stage present, up to `stage` (`"daemon"`,
        `"coldplugged"` or `"settled"`), as a list for `requires`. Empty when there is no device
        manager.

        Most units need at most `"coldplugged"`. Use `"settled"` only when every device must
        already be handled.

        ```nix
        providers.services.units.foo.requires = config.providers.devices.lib.upTo "settled";
        ```

        `withLibudev pkg`: `pkg` built against {option}`providers.devices.libudev`. Its `udev`
        and `eudev` arguments become that libudev, and any of libgudev, libusb1, libcamera,
        libinput, libwacom and libmtp it takes are rebuilt the same way. `pkg` itself when
        `libudev` is `null`.

        ```nix
        default = config.providers.devices.lib.withLibudev pkgs.upower;
        ```
      '';
    };

    rules = {
      packages = lib.mkOption {
        type = with lib.types; listOf path;
        default = [ ];
        description = ''
          Packages providing udev-format rules and hwdb files, in
          {file}`«pkg»/{etc,lib,var/lib}/udev/{rules.d,hwdb.d}`.

          Device managers that do not read udev rules ignore these.
        '';
        apply = map lib.getBin;
      };

      nodes = lib.mkOption {
        type = lib.types.attrsOf (entry {
          owner = lib.mkOption {
            type = lib.types.str;
            default = "root";
            description = "Owner of the node.";
          };
          group = lib.mkOption {
            type = lib.types.str;
            default = "root";
            description = "Group of the node.";
          };
          mode = lib.mkOption {
            type = lib.types.str;
            example = "0660";
            description = "Mode of the node, in octal.";
          };
          tags = lib.mkOption {
            type = with lib.types; listOf str;
            default = [ ];
            example = [ "uaccess" ];
            description = ''
              udev tags for the node.

              Ignored by device managers that do not read udev rules.
            '';
          };
          staticNode = lib.mkOption {
            type = with lib.types; nullOr str;
            default = null;
            example = "uinput";
            description = ''
              Node name to apply this rule to at boot, before the device exists (udev's
              `static_node`).

              Ignored by device managers that do not read udev rules.
            '';
          };
        });
        default = { };
        example = lib.literalExpression ''
          {
            i2c = {
              match.kernel = "i2c-[0-9]*";
              group = "i2c";
              mode = "0660";
            };
          }
        '';
        description = "Ownership and mode of device nodes for matching devices.";
      };

      attributes = lib.mkOption {
        type = lib.types.attrsOf (entry {
          attribute = lib.mkOption {
            type = lib.types.str;
            example = "brightness";
            description = "File name of the attribute in the device's sysfs directory.";
          };
          group = lib.mkOption {
            type = lib.types.str;
            description = "Group given to the attribute.";
          };
          mode = lib.mkOption {
            type = lib.types.str;
            example = "g+w";
            description = "Mode change applied to the attribute, in chmod(1) syntax.";
          };
        });
        default = { };
        description = "Permissions applied to a sysfs attribute of matching devices when they are added.";
      };

      actions = lib.mkOption {
        type = lib.types.attrsOf (entry {
          on = lib.mkOption {
            type = lib.types.enum [
              "add"
              "remove"
              "any"
            ];
            default = "add";
            description = "Events that run the command.";
          };
          command = lib.mkOption {
            type = lib.types.str;
            description = ''
              Command to run, with the event's environment (`ACTION`, `DEVPATH`, `MAJOR`,
              `MINOR`, ...).

              Not run through a shell. Use a script for anything more than a single command.
            '';
          };
        });
        default = { };
        description = "Commands run on events from matching devices.";
      };

      extra = lib.mkOption {
        type = with lib.types; attrsOf lines;
        default = { };
        example = lib.literalExpression ''{ mdevd = "nvidia 0:0 666 ! @''${script}"; }'';
        description = ''
          Rules in a device manager's native format, keyed by backend name. Used only by that
          backend.
        '';
      };

      udevPackages = lib.mkOption {
        type = with lib.types; listOf path;
        internal = true;
        readOnly = true;
        default = cfg.rules.packages ++ udevRules;
        description = ''
          {option}`providers.devices.rules.packages` plus the other rules rendered in udev
          format. For backends that read udev rules.
        '';
      };
    };
  };

  config = {
    assertions = map (e: {
      assertion = !emptyMatch e;
      message = "providers.devices.rules.${e.name} has an empty `match`, which would apply to every device.";
    }) entries;

    # The links udev makes at startup, for every backend: other device managers do not, and
    # bash's process substitution (`<(...)`) needs /dev/fd.
    providers.services.tmpfiles.rules =
      lib.mapAttrsToList
        (name: target: {
          path = "/dev/${name}";
          type.symlink.argument = target;
        })
        {
          fd = "/proc/self/fd";
          stdin = "/proc/self/fd/0";
          stdout = "/proc/self/fd/1";
          stderr = "/proc/self/fd/2";
        };

    providers.services.units = lib.mkMerge [
      (lib.mkIf (cfg.coldplug != null) {
        devices-coldplugged = {
          description = "trigger coldplug events";
          requires = upTo "daemon";
          type.oneshot.command = cfg.coldplug;
        };
      })

      (lib.mkIf (cfg.settle != null) {
        devices-settled = {
          description = "wait for the device queue to drain";
          requires = upTo "coldplugged";
          type.oneshot.command = cfg.settle;
        };
      })
    ];
  };
}
