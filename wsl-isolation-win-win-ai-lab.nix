{ config, lib, ... }:

let
  user = config.userSeparation.user;
  uid = config.userSeparation.uid;
  gid = config.users.groups.users.gid;

  agentDrvfs = [ "uid=${toString uid}" "gid=${toString gid}" "umask=077" "nofail" ];

  aivmPathFile = ./aivm-path;
  bom = builtins.fromJSON ''"﻿"'';
  aivmPath =
    if builtins.pathExists aivmPathFile
    then lib.strings.trim (lib.replaceStrings [ bom ] [ "" ] (builtins.readFile aivmPathFile))
    else null;
in
{
  wsl.defaultUser = user;

  wsl.wslConf.interop.enabled = false;
  wsl.wslConf.interop.appendWindowsPath = false;
  wsl.interop.register = false;
  wsl.interop.includePath = false;
  wsl.startMenuLaunchers = false;

  wsl.wslConf.automount.enabled = true;
  wsl.wslConf.automount.root = "/win";
  wsl.wslConf.automount.options = "uid=0,gid=0,umask=077";
  wsl.wslConf.automount.mountFsTab = false;

  systemd.tmpfiles.rules = [
    "d /win 0700 root root -"

    "z /mnt/wslg 0700 root root -"
  ];

  fileSystems = {
    "/mnt/d" = {
      device = "D:";
      fsType = "drvfs";
      options = agentDrvfs;
    };
  } // lib.optionalAttrs (aivmPath != null) {
    "/mnt/aivm" = {
      device = aivmPath;
      fsType = "drvfs";
      options = agentDrvfs;
    };
  };

  warnings = lib.optional (aivmPath == null)
    "windows-isolation-win-win-ai-lab.nix: /etc/nixos/aivm-path is missing, /mnt/aivm is not mounted (run build.bat or create it with the Windows path, e.g. C:\\Users\\<you>\\aivm).";

  systemd.units."tmp-.X11\\x2dunix-X0.mount".enable = lib.mkForce false;

  wsl.wslConf.network.generateResolvConf = false;
  networking.resolvconf.enable = false;
  environment.etc."resolv.conf" = lib.mkForce {
    mode = "0644";
    text = ''
      nameserver 10.255.255.254
    '';
  };

  networking.nftables.enable = true;

  networking.firewall.checkReversePath = false;

  networking.nftables.tables.block-shares = {
    family = "inet";
    content = ''
      chain output {
        type filter hook output priority 0; policy accept;
        tcp dport { 139, 445, 2049 } drop
        udp dport { 137, 138, 2049 } drop
      }
    '';
  };

  networking.nftables.tables.agent-isolation = {
    family = "inet";
    content = ''
      set private4 {
        type ipv4_addr; flags interval
        elements = { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16,
                     100.64.0.0/10, 224.0.0.0/4, 255.255.255.255 }
      }
      set private6 {
        type ipv6_addr; flags interval
        elements = { fc00::/7, fe80::/10, ff00::/8 }
      }
      chain output {
        type filter hook output priority 0; policy accept;
        meta skuid != ${toString uid} accept

        ip  daddr @private4 meta l4proto { tcp, udp } th dport 53 accept
        ip6 daddr @private6 meta l4proto { tcp, udp } th dport 53 accept

        ip  daddr @private4 drop
        ip6 daddr @private6 drop
      }
    '';
  };
}
