{ config, lib, pkgs, ... }:

let
  llamaCpp = pkgs.llama-cpp.override { cudaSupport = true; };

  cfg = config.llamaServer;

  home = config.users.users.${config.userSeparation.user}.home;

  nvidiaSmi = pkgs.writeShellScriptBin "nvidia-smi" ''
    export LD_LIBRARY_PATH=/usr/lib/wsl/lib''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}
    exec ${pkgs.glibc}/lib/ld-linux-x86-64.so.2 /usr/lib/wsl/lib/nvidia-smi "$@"
  '';

  # Models offered to opencode and pi; the others are only reachable through the API.
  agentModels = lib.filterAttrs (_: model: model.agents) cfg.models;

  # What the agents list under cfg.alias.
  defaultEntry = cfg.models.${cfg.defaultModel} // { name = "local model (llama.cpp)"; };

  # With this file llama-server runs as a router: it offers every section as a model id
  # and starts the one a request asks for. n-gpu-layers is left unset on purpose, so that
  # llama-server fits each model to the VRAM: all layers on the GPU where they fit, the
  # rest in RAM where they do not.
  modelsPreset = pkgs.writeText "llama-models.ini" (lib.generators.toINI { } (
    { "*".jinja = true; }
    // lib.mapAttrs (id: model:
      { model = model.path; ctx-size = model.context; }
      // lib.optionalAttrs (model.mmproj != null) { inherit (model) mmproj; }
      // lib.optionalAttrs model.embeddings { embeddings = true; }
      // lib.optionalAttrs (id == cfg.defaultModel) {
        alias = cfg.alias;
        load-on-startup = true;
      }
    ) cfg.models
  ));

  # The service takes its arguments from cfg.argsFile when the agent has written one
  # (llama-management-skill-win-ai-lab.nix) and from cfg.defaultArgs otherwise, so a boot
  # without that file offers all models and autoloads the default one.
  # $args is unquoted on purpose, to be word-split; set -f keeps a glob character inside
  # it from expanding. --alias/--host/--port come last, where they win over anything the
  # file sets: the generated opencode and pi provider entries point at them. The router
  # gets no --alias, the default model's section in modelsPreset has it instead.
  llamaStart = pkgs.writeShellScript "llama-server-start" ''
    set -f
    if [ -r "${cfg.argsFile}" ]; then
      args="$(cat "${cfg.argsFile}")"
    else
      args="${cfg.defaultArgs}"
    fi
    case " $args " in
      *" --models-preset "*) ;;
      *) args="$args --alias ${cfg.alias}" ;;
    esac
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

    alias = lib.mkOption {
      type = lib.types.str;
      default = "local";
      description = ''
        Model id of the default model, next to its own one. Deliberately not the name of a
        GGUF: it is a stable endpoint name for the agents' provider entries, and stays valid
        when the agent overrides the arguments to load some other GGUF.
      '';
    };

    models = lib.mkOption {
      description = ''
        Models llama-server offers, keyed by model id. One is loaded at a time; a request
        for another one swaps it.
      '';
      type = lib.types.attrsOf (lib.types.submodule {
        options = {
          name = lib.mkOption {
            type = lib.types.str;
            description = "Name shown in the agents' model lists.";
          };

          path = lib.mkOption {
            type = lib.types.str;
            description = "The GGUF; of a split one, the first part.";
          };

          context = lib.mkOption {
            type = lib.types.str;
            default = cfg.context;
            description = "Context size, and the limit advertised to the agents.";
          };

          mmproj = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "Multimodal projector GGUF, for a model that is to read images.";
          };

          embeddings = lib.mkOption {
            type = lib.types.bool;
            default = false;
            description = "Whether this is an embedding model.";
          };

          agents = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = ''
              Whether opencode and pi list the model. Off for those that cannot call tools
              and are therefore of no use to them.
            '';
          };
        };
      });
    };

    defaultModel = lib.mkOption {
      type = lib.types.str;
      default = "qwen3.8-27b";
      description = ''
        Id of the model loaded on boot, unless the agent has overridden the arguments.
      '';
    };

    context = lib.mkOption {
      type = lib.types.str;
      default = "65536";
      description = "Context size of the models that do not set their own.";
    };

    modelsDir = lib.mkOption {
      type = lib.types.str;
      default = "/mnt/d/LMStudio/models";
      description = "Where the GGUFs live; the skill lists this folder.";
    };

    defaultArgs = lib.mkOption {
      type = lib.types.str;
      default = "--models-preset ${modelsPreset} --models-max 1";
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
    # The models on D:, under the ids LM Studio gives them. The contexts are chosen so that
    # everything but Llama 4 Scout fits into 32 GB of VRAM completely.
    llamaServer.models =
      let
        lmstudio = "${cfg.modelsDir}/lmstudio-community";
        unsloth = "${cfg.modelsDir}/unsloth";
      in
      {
        "devstral-small-2-2512" = {
          name = "Devstral Small 2 24B";
          path = "${lmstudio}/Devstral-Small-2-24B-Instruct-2512-GGUF/Devstral-Small-2-24B-Instruct-2512-Q4_K_M.gguf";
        };
        "gemma-3-4b" = {
          name = "Gemma 3 4B";
          path = "${lmstudio}/gemma-3-4b-it-GGUF/gemma-3-4b-it-Q4_K_M.gguf";
          agents = false;
        };
        "gemma-4-26b-a4b-qat" = {
          name = "Gemma 4 26B A4B QAT";
          path = "${lmstudio}/gemma-4-26B-A4B-it-QAT-GGUF/gemma-4-26B-A4B-it-QAT-Q4_0.gguf";
        };
        "gemma-4-31b" = {
          name = "Gemma 4 31B";
          path = "${lmstudio}/gemma-4-31B-it-GGUF/gemma-4-31B-it-Q4_K_M.gguf";
        };
        "gemma-4-e4b" = {
          name = "Gemma 4 E4B";
          path = "${lmstudio}/gemma-4-E4B-it-GGUF/gemma-4-E4B-it-Q4_K_M.gguf";
        };
        "glm-4.7-flash-claude-opus-4.5-distill" = {
          name = "GLM 4.7 Flash (Claude Opus 4.5 distill)";
          path = "${cfg.modelsDir}/TeichAI/GLM-4.7-Flash-Claude-Opus-4.5-High-Reasoning-Distill-GGUF/glm-4.7-flash-claude-4.5-opus.q4_k_m.gguf";
        };
        # 57 GB: partly in RAM, and slow.
        "llama-4-scout" = {
          name = "Llama 4 Scout 17B 16E";
          path = "${unsloth}/Llama-4-Scout-17B-16E-Instruct-GGUF/Llama-4-Scout-17B-16E-Instruct-Q4_K_S-00001-of-00002.gguf";
        };
        "ministral-3-3b" = {
          name = "Ministral 3 3B";
          path = "${lmstudio}/Ministral-3-3B-Instruct-2512-GGUF/Ministral-3-3B-Instruct-2512-Q4_K_M.gguf";
        };
        "ministral-3-14b" = {
          name = "Ministral 3 14B";
          path = "${unsloth}/Ministral-3-14B-Instruct-2512-GGUF/Ministral-3-14B-Instruct-2512-Q4_K_S.gguf";
        };
        "mistral-nemo-instruct-2407" = {
          name = "Mistral Nemo 12B";
          path = "${lmstudio}/Mistral-Nemo-Instruct-2407-GGUF/Mistral-Nemo-Instruct-2407-Q4_K_M.gguf";
        };
        "mistral-small-3.2" = {
          name = "Mistral Small 3.2 24B";
          path = "${unsloth}/Mistral-Small-3.2-24B-Instruct-2506-GGUF/Mistral-Small-3.2-24B-Instruct-2506-Q4_K_S.gguf";
        };
        # 512 tokens is what it was trained on.
        "multilingual-e5-large-instruct" = {
          name = "Multilingual E5 Large";
          path = "${cfg.modelsDir}/Ralriki/multilingual-e5-large-instruct-GGUF/multilingual-e5-large-instruct-q8_0.gguf";
          context = "512";
          embeddings = true;
          agents = false;
        };
        "olmocr-2-7b" = {
          name = "olmOCR 2 7B";
          path = "${lmstudio}/olmOCR-2-7B-1025-GGUF/olmOCR-2-7B-1025-Q4_K_M.gguf";
          mmproj = "${lmstudio}/olmOCR-2-7B-1025-GGUF/mmproj-olmOCR-2-7B-1025-F16.gguf";
          agents = false;
        };
        "qwen3.5-35b-a3b" = {
          name = "Qwen3.5 35B A3B";
          path = "${lmstudio}/Qwen3.5-35B-A3B-GGUF/Qwen3.5-35B-A3B-Q4_K_M.gguf";
        };
        "qwen3.6-27b" = {
          name = "Qwen3.6 27B";
          path = "${lmstudio}/Qwen3.6-27B-GGUF/Qwen3.6-27B-Q4_K_M.gguf";
        };
        "qwen3.8-27b" = {
          name = "Qwen3.8 27B";
          path = "${lmstudio}/Qwen3.8-27B-GGUF/Qwen3.8-27B-Q4_K_M.gguf";
        };
        "qwq-32b" = {
          name = "QwQ 32B";
          path = "${lmstudio}/QwQ-32B-GGUF/QwQ-32B-Q4_K_M.gguf";
          context = "32768";
        };
        "swift-qwen3.8-27b" = {
          name = "Swift Qwen3.8 27B";
          path = "${cfg.modelsDir}/ukisai/Swift-Qwen3.8-27B-GGUF/Swift-Qwen3.8-27B-Q4_K_S.gguf";
        };
      };

    nix.settings = {
      substituters = [ "https://cache.nixos-cuda.org" ];
      trusted-public-keys = [
        "cache.nixos-cuda.org:74DUi4Ye579gUqzH4ziL9IyiJBlDpMRn9MBN8oNan9M="
      ];
    };

    # D: holds the models (modelsDir). Every AI lab PC has one, so unlike the host-specific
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
      description = "llama.cpp server (local models for opencode)";
      unitConfig.ConditionUser = "agent";

      wantedBy = [ "default.target" ];

      environment.LD_LIBRARY_PATH = "/usr/lib/wsl/lib";

      serviceConfig = {
        ExecStart = "${llamaStart}";
        Restart = "on-failure";
        RestartSec = 5;
      };
    };

    agents.extraOpencodeProviders.llamacpp = {
      npm = "@ai-sdk/openai-compatible";
      name = "llama-server (local)";
      options.baseURL = "http://127.0.0.1:${cfg.port}/v1";
      models = lib.mapAttrs (_: model: {
        inherit (model) name;
        limit = {
          context = lib.toInt model.context;
          output = 8192;
        };
      }) (agentModels // { ${cfg.alias} = defaultEntry; });
    };

    # llama-server checks no key, but pi lists a model only once it has one to send.
    agents.extraPiProviders.llamacpp = {
      name = "llama-server (local)";
      baseUrl = "http://127.0.0.1:${cfg.port}/v1";
      api = "openai-completions";
      apiKey = "none";
      models = lib.mapAttrsToList (id: model: {
        inherit id;
        inherit (model) name;
        contextWindow = lib.toInt model.context;
        maxTokens = 8192;
      }) (agentModels // { ${cfg.alias} = defaultEntry; });
    };
  };
}
