{ config, lib, pkgs, ... }:

let
  llamaCpp = pkgs.llama-cpp.override { cudaSupport = true; };

  modelPath = "/mnt/d/LMStudio/models/lmstudio-community/Qwen3.8-27B-GGUF/Qwen3.8-27B-Q4_K_M.gguf";
  alias = "qwen3.8-27b";
  context = "65536";
  port = "8080";

  nvidiaSmi = pkgs.writeShellScriptBin "nvidia-smi" ''
    export LD_LIBRARY_PATH=/usr/lib/wsl/lib''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}
    exec ${pkgs.glibc}/lib/ld-linux-x86-64.so.2 /usr/lib/wsl/lib/nvidia-smi "$@"
  '';

  oc = pkgs.writeShellScriptBin "oc" ''
    systemctl --user start llama-server
    echo "waiting for llama-server ..."
    until ${pkgs.curl}/bin/curl -sf http://127.0.0.1:${port}/health >/dev/null; do
      if ! systemctl --user is-active --quiet llama-server; then
        echo "llama-server failed; see: journalctl --user -u llama-server" >&2
        exit 1
      fi
      sleep 1
    done
    exec opencode "$@"
  '';
in
{
  nix.settings = {
    substituters = [ "https://cache.nixos-cuda.org" ];
    trusted-public-keys = [
      "cache.nixos-cuda.org:74DUi4Ye579gUqzH4ziL9IyiJBlDpMRn9MBN8oNan9M="
    ];
  };

  # D: holds the model (modelPath). Every AI lab PC has one, so unlike the host-specific
  # folders in /var/lib/aivm/mounts (wsl-isolation-win-win-ai-lab.nix) it is a fixed
  # entry. Same drvfs options as those: read/write for the agent, nobody else. nofail
  # keeps a host without D: booting instead of dropping into emergency mode;
  # scripts\win_ai_lab\build.bat checks that it is mounted.
  fileSystems."/mnt/d" = {
    device = "D:";
    fsType = "drvfs";
    options = [
      "uid=${toString config.userSeparation.uid}"
      "gid=${toString config.users.groups.users.gid}"
      "umask=077"
      "nofail"
    ];
  };

  wsl.useWindowsDriver = true;
  hardware.graphics.enable = true;
  nixpkgs.config.allowUnfree = true;

  environment.sessionVariables.LD_LIBRARY_PATH = [ "/usr/lib/wsl/lib" ];

  environment.shellAliases.nvidia-smi = "${nvidiaSmi}/bin/nvidia-smi";

  environment.systemPackages = [
    llamaCpp
    nvidiaSmi
    oc
  ];

  systemd.user.services.llama-server = {
    description = "llama.cpp server (local model for opencode)";
    unitConfig.ConditionUser = "agent";

    wantedBy = [ "default.target" ];

    environment.LD_LIBRARY_PATH = "/usr/lib/wsl/lib";

    serviceConfig = {
      ExecStart = builtins.concatStringsSep " " [
        "${llamaCpp}/bin/llama-server"
        "-m ${modelPath}"
        "--alias ${alias}"
        "-ngl 99 -c ${context} --jinja"
        "--host 127.0.0.1 --port ${port}"
      ];
      Restart = "on-failure";
      RestartSec = 5;
    };
  };

  agents.extraOpencodeProviders.llamacpp = {
    npm = "@ai-sdk/openai-compatible";
    name = "llama-server (local)";
    options.baseURL = "http://127.0.0.1:${port}/v1";
    models.${alias} = {
      name = "Qwen3.8 27B (local)";
      limit = {
        context = lib.toInt context;
        output = 8192;
      };
    };
  };

  # llama-server checks no key, but pi lists a model only once it has one to send.
  agents.extraPiProviders.llamacpp = {
    name = "llama-server (local)";
    baseUrl = "http://127.0.0.1:${port}/v1";
    api = "openai-completions";
    apiKey = "none";
    models = [
      {
        id = alias;
        name = "Qwen3.8 27B (local)";
        contextWindow = lib.toInt context;
        maxTokens = 8192;
      }
    ];
  };
}
