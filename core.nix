{ pkgs, lib, ... }:
{
  programs.git = {
    enable = true;
    config = {
      user.name = "agent";
      user.email = lib.mkDefault "agent";
    };
  };

  environment.systemPackages = with pkgs; [
    jq
    python3
    htop
    uv
    nodejs
    distrobox
  ];

  virtualisation.podman.enable = true;

  services.envfs.enable = true;
}

