{ config, lib, pkgs, ... }:

let
  llamaCpp = pkgs.llama-cpp.override { cudaSupport = true; };

  cfg = config.llamaServer;

  home = config.users.users.${config.userSeparation.user}.home;

  nvidiaSmi = pkgs.writeShellScriptBin "nvidia-smi" ''
    export LD_LIBRARY_PATH=/usr/lib/wsl/lib''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}
    exec ${pkgs.glibc}/lib/ld-linux-x86-64.so.2 /usr/lib/wsl/lib/nvidia-smi "$@"
  '';

  # The service takes its arguments from cfg.argsFile when the agent has written one
  # (llama-management-skill-win-ai-lab.nix) and from cfg.defaultArgs otherwise, so a boot
  # without that file autoloads the default model exactly as a hardcoded ExecStart did.
  # $args is unquoted on purpose, to be word-split; set -f keeps a glob character inside
  # it from expanding. --host/--port come last, where they win over anything the file sets:
  # the generated opencode and pi provider entries point at them. No --alias, so that the
  # agents show the model itself (cfg.modelName) instead of a generic local endpoint.
  llamaStart = pkgs.writeShellScript "llama-server-start" ''
    set -f
    if [ -r "${cfg.argsFile}" ]; then
      args="$(cat "${cfg.argsFile}")"
    else
      args="${cfg.defaultArgs}"
    fi
    exec ${llamaCpp}/bin/llama-server $args --host 127.0.0.1 --port ${cfg.port}
  '';

  oc = pkgs.writeShellScriptBin "oc" ''
    systemctl --user start llama-server
    echo "waiting for llama-server ..."
    until ${pkgs.curl}/bin/curl -sf http://127.0.0.1:${cfg.port}/health >/dev/null; do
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
  # Shared with llama-management-skill-win-ai-lab.nix, which lets the agent restart the
  # service and rewrite its arguments at runtime.
  options.llamaServer = {
    port = lib.mkOption {
      type = lib.types.str;
      default = "8080";
      description = "Port llama-server listens on; part of the provider entries below.";
    };

    modelPath = lib.mkOption {
      type = lib.types.str;
      default =
        "/mnt/d/LMStudio/models/ukisai/Swift-Qwen3.8-27B-GGUF/Swift-Qwen3.8-27B-Q4_K_S.gguf";
      description = "GGUF loaded on boot, unless the agent has overridden the arguments.";
    };

    modelId = lib.mkOption {
      type = lib.types.str;
      default = baseNameOf cfg.modelPath;
      description = ''
        Model id in the agents' provider entries. The service passes no --alias, so this
        follows modelPath: that file name is what llama-server advertises. Serving one
        model it ignores the id a request carries, so the entry keeps working while the
        agent has another GGUF loaded.
      '';
    };

    modelName = lib.mkOption {
      type = lib.types.str;
      default = "Swift Qwen3.8 27B";
      description = "Name the agents show for modelId; to be changed along with modelPath.";
    };

    context = lib.mkOption {
      type = lib.types.str;
      default = "65536";
      description = "Context size for defaultArgs, and the limit advertised to the agents.";
    };

    modelsDir = lib.mkOption {
      type = lib.types.str;
      default = "/mnt/d/LMStudio/models";
      description = "Where the GGUFs live; the skill lists this folder.";
    };

    defaultArgs = lib.mkOption {
      type = lib.types.str;
      default = "-m ${cfg.modelPath} -ngl 99 -c ${cfg.context} --jinja";
      description = "llama-server arguments used while argsFile does not exist.";
    };

    argsFile = lib.mkOption {
      type = lib.types.str;
      default = "${home}/.config/llama-server/args";
      description = ''
        Agent-writable file holding the llama-server arguments, one line. Written by
        llama-manage, read by the service at every start; absent means defaultArgs.
      '';
    };
  };

  config = {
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
        ExecStart = "${llamaStart}";
        Restart = "on-failure";
        RestartSec = 5;
      };
    };

    # The local model is what this variant exists for, so the agents start on it; the
    # cloud providers stay a model switch away.
    agents.defaultModel = "llamacpp/${cfg.modelId}";

    agents.extraOpencodeProviders.llamacpp = {
      npm = "@ai-sdk/openai-compatible";
      name = "llama-server (local)";
      options.baseURL = "http://127.0.0.1:${cfg.port}/v1";
      models.${cfg.modelId} = {
        name = cfg.modelName;
        limit = {
          context = lib.toInt cfg.context;
          output = 8192;
        };
      };
    };

    # llama-server checks no key, but pi lists a model only once it has one to send.
    agents.extraPiProviders.llamacpp = {
      name = "llama-server (local)";
      baseUrl = "http://127.0.0.1:${cfg.port}/v1";
      api = "openai-completions";
      apiKey = "none";
      models = [
        {
          id = cfg.modelId;
          name = cfg.modelName;
          contextWindow = lib.toInt cfg.context;
          maxTokens = 8192;
        }
      ];
    };
  };
}
