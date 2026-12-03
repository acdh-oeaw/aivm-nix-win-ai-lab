{ modulesPath, config, lib, pkgs, ... }:

{
  options.autobuild.common = lib.mkOption {
    type = lib.types.attrs;
    readOnly = true;
    description = ''
      Common systemd service settings for units that run `nixos-rebuild switch`.
      Host-specific units merge their own settings on top, e.g.
        systemd.services.foo = config.autobuild.common // { ... };
    '';
  };

  config = {
    autobuild.common = {
      wants = [ "network-online.target" ];
      restartIfChanged = false;
      environment = config.nix.envVars // {
        inherit (config.environment.sessionVariables) NIX_PATH;
        HOME = "/root";
      };
      path = [ config.system.build.nixos-rebuild config.nix.package config.systemd.package pkgs.git pkgs.coreutils ];
      serviceConfig.Type = "oneshot";

      # WARNING! THIS SCRIPT DEFINES THE AUTO UPDATE BEHAVIOR. IF IT'S MADE NON-FUNCTIONAL, UPDATES
      # MUST BE RE-ENABLED MANUALLY
      script = ''
        if systemctl is-active --quiet nixos-rebuild-switch-to-configuration.service; then
          echo "another nixos-rebuild switch is running, skipping"
          exit 0
        fi
        cd /etc/nixos
        git fetch origin main
        git reset --hard origin/main
        nixos-rebuild switch
      '';
    };

    systemd.services.rebuild-on-boot = config.autobuild.common // {
      description = "Fetch /etc/nixos from git and rebuild on boot";
      wantedBy = [ "multi-user.target" ];
      after = [ "network-online.target" ];
    };
  };
}
