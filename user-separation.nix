{ config, lib, ... }:

{
  options.userSeparation = {
    user = lib.mkOption {
      type = lib.types.str;
      default = "agent";
      description = "Unprivileged user agents run as.";
    };

    uid = lib.mkOption {
      type = lib.types.int;
      default = 1000;
      description = "Fixed uid for userSeparation.user.";
    };
  };

  config =
    let
      user = config.userSeparation.user;
      uid = config.userSeparation.uid;
    in
    {
      users.users.${user} = {
        inherit uid;
        isNormalUser = true;
        extraGroups = lib.mkForce [ ];
      };

      security.sudo.enable = false;
      security.sudo-rs.enable = false;
      security.doas.enable = false;
      security.pam.services.su.requireWheel = true;
      users.users.root.hashedPassword = "!";
      users.users.root.initialHashedPassword = lib.mkForce null;
    };
}
