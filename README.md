# harmonix

<p align="center">
  <img src="assets/harmonix-logo.svg" width="160" alt="harmonix logo">
</p>

<p align="center">
  <a href="https://nixos.org"><img src="https://img.shields.io/badge/Built_with-Nix-5277C3?logo=nixos&logoColor=white" alt="Built with Nix"></a>
  <a href="https://discord.gg/8bGhgD8MtB"><img src="https://img.shields.io/badge/Discord-Join-5865F2?logo=discord&logoColor=white" alt="Discord"></a>
</p>

`harmonix` — a daily-drivable experimental OS, a soft fork of [finix](https://github.com/finix-community/finix), supporting a variety of init systems and service managers. Harmonix can run finit, dinit, s6-rc (via s6-linux-init), runit, openrc, or systemd as both PID 1 and service manager, or use sinit or nxinit as PID 1 to host harmonix-rc or perp as the service manager.

---

An example of defining a service in `nix`, which runs on any of harmonix's init systems:

```nix
{ config, pkgs, ... }:
{
  providers.services.units.network-manager = {
    description = "network manager service";
    requires = [ "tmpfiles-setup" ]
      ++ config.providers.services.lib.present [ "dbus" "syslogd" ];
    type.service.command = "${pkgs.networkmanager}/bin/NetworkManager -n";
  };
}
```

## Getting Started

[Documentation](https://harmonix-community.github.io/harmonix)

`harmonix` does not yet have a disk image available to download - installation will need to take place from a standard NixOS image, which can be downloaded [here](https://nixos.org/download#nixos-iso). You may download and burn either the minimal image or the graphical image and the steps will remain the same. 

For an installation guide, see [Installation](https://harmonix-community.github.io/harmonix/installation.html) on our documentation site.
# `cachix` binary cache

A binary cache is generously provided by the [cachix](https://www.cachix.org/) free tier offering.

```nix
services.nix-daemon.settings = {
  substituters = [ "https://ginix.cachix.org" ];
  trusted-public-keys = [ "ginix.cachix.org-1:a3ZX0PmrMal5oRXP0U10n9h/Fvhdrz5pcpL6ApmX7Yg=" ];
};
```

## See also

- [harmonix options search](https://harmonix-community.github.io/harmonix/options.html)
- [harmonix community modules](https://github.com/harmonix-community/community-modules/)
- [finit](https://finit-project.github.io/)
- [dinit](https://davmac.org/projects/dinit)
- [s6-rc](https://skarnet.org/software/s6-rc/)
- [runit](http://smarden.org/runit)
- [OpenRC](https://github.com/OpenRC/openrc)
- [sinit](https://tools.suckless.org/sinit)
- [nxinit](https://github.com/bunless/nxinit)
- [perp](http://b0llix.net/perp/)
