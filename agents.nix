
{ config, lib, pkgs, ... }:

let
  user = config.userSeparation.user;
  group = config.users.users.${user}.group;
  home = config.users.users.${user}.home;

  unstableAvailable = (builtins.tryEval <nixos-unstable>).success;
  defaultOpencodePackage =
    if unstableAvailable
    then (import <nixos-unstable> { system = pkgs.stdenv.hostPlatform.system; }).opencode
    else pkgs.opencode;
in
{
  options.agents = {
    instructions = lib.mkOption {
      type = lib.types.lines;
      default = ''
        # Environment
        - You are running inside a disposable VM, as an unprivileged user (no sudo/root).
        - For packages you need only for the current session, use `nix-shell -p <package>` or
          `nix shell nixpkgs#<package>`; this does not persist across VM restarts. There is no way
          for you to make a package or config change permanent yourself (that needs root, which you
          don't have): ask the human to add it to the repo's nix config instead.
        - should another linux environment be necessary, you may also use podman or distrobox
        - Binaries live in /run/current-system/sw/bin; /usr/bin is mostly empty.
        - /mnt/aivm/ is a folder shared from the host. Files there are the user's real files;
          everything else in the VM can be freely changed or deleted.
        - When creating git commits, only do this in a separate branch 'agent', never on 'main' or
          'master'. The seperate branch 'agent' should be temporarary and always forked anew from
          main. Also never modify or push into 'main' yourself; only the human user will pull in the
          changes from 'agent' themselves. Tell the user, they should issue `git checkout main &&
          git merge --no-ff agent`.
        - As git user and git email provide your own model and if available LLM API provider.
      '';
      description = "Agent instructions (CLAUDE.md / AGENTS.md content).";
    };

    defaultModel = lib.mkOption {
      type = lib.types.str;
      default = "dhinfra/deepseek-v4.1-flash";
      description = ''
        `provider/model` the agents start on: opencode's `model`, and pi's defaultProvider
        plus defaultModel. The provider has to be one configured below or added through
        extraOpencodeProviders / extraPiProviders.
      '';
    };

    opencodePackage = lib.mkOption {
      type = lib.types.package;
      default = defaultOpencodePackage;
      description = "opencode package to install.";
    };

    extraOpencodeProviders = lib.mkOption {
      type = lib.types.attrsOf lib.types.attrs;
      default = { };
      description = "Extra entries merged into opencode.json's `provider`, keyed by provider name.";
    };

    extraPiProviders = lib.mkOption {
      type = lib.types.attrsOf lib.types.attrs;
      default = { };
      description = "Extra entries merged into pi's models.json `providers`, keyed by provider name.";
    };
  };

  config =
    let
      agentInstructions = pkgs.writeText "agent-instructions.md" config.agents.instructions;

      # agents.defaultModel split for pi, which keeps provider and model id apart. An
      # elemAt out of bounds is the error for a value without the "provider/" part.
      piDefault = lib.splitString "/" config.agents.defaultModel;
    in
    {
      environment.systemPackages = with pkgs; [
        pi-coding-agent
        config.agents.opencodePackage
        claude-code
        codex
      ];

      systemd.tmpfiles.settings."10-agents" = {
        "${home}/.claude".d = { mode = "0700"; inherit user group; };
        "${home}/.claude/CLAUDE.md"."L+".argument = "${agentInstructions}";

        "${home}/.config/".d = { mode = "0700"; inherit user group; };
        "${home}/.config/opencode".d = { mode = "0700"; inherit user group; };
        "${home}/.config/opencode/AGENTS.md"."L+".argument = "${agentInstructions}";

        "${home}/.pi/".d = { mode = "0700"; inherit user group; };
        "${home}/.pi/agent/".d = { mode = "0700"; inherit user group; };
        "${home}/.pi/agent/AGENTS.md"."L+".argument = "${agentInstructions}";

        "${home}/.codex".d = { mode = "0700"; inherit user group; };
        "${home}/.codex/AGENTS.md"."L+".argument = "${agentInstructions}";
      };

      # -- claude ----------------------------------------------------------------------------------
      nixpkgs.config.allowUnfreePredicate = pkg:
        builtins.elem (lib.getName pkg) [ "claude-code" ];

      systemd.tmpfiles.settings."10-claude" = {
        "${home}/.claude.json"."f" = {
          mode = "0600"; inherit user group;
          argument = builtins.toJSON {
            hasCompletedOnboarding = true;
            projects = {
              "/mnt/aivm".hasTrustDialogAccepted = true;
              "/home/agent".hasTrustDialogAccepted = true;
            };
          };
        };
      };

      # -- opencode --------------------------------------------------------------------------------
      systemd.tmpfiles.settings."10-opencode" = {
        "${home}/.config/opencode/opencode.json"."f+" = {
          mode = "0600"; inherit user group;
          argument = builtins.toJSON {
            "$schema" = "https://opencode.ai/config.json";
            model = config.agents.defaultModel;
            provider = {
              dhinfra = {
                npm = "@ai-sdk/openai-compatible";
                name = "DH Infra Graz";
                options = {
                  baseURL = "https://api.dhinfra.uni-graz.at/v1";
                  apiKey = "{env:DHINFRA_API_KEY}";
                };
                models = {
                  "deepseek-v4.1-flash".name = "DeepSeek V4.1 Flash";
                  "glm-5.3-flash".name = "glm-5.3-flash";
                };
              };
              "acdh-v100" = {
                npm = "@ai-sdk/openai-compatible";
                name = "ACDH V100";
                options = {
                  baseURL = "https://llama.acdh-dev.oeaw.ac.at/v1";
                  apiKey = "{env:ACDH_V100_API_KEY}";
                };
                models = {
                  "unsloth/Qwen3.8-27B-GGUF:Q4_0".name = "Qwen 3.8-27B (local)";
                };
              };
            } // config.agents.extraOpencodeProviders;
          };
        };
      };

      # -- pi.dev ----------------------------------------------------------------------------------
      systemd.tmpfiles.settings."10-pi" = {
        "${home}/.pi/agent/models.json"."f+" = {
          mode = "0600"; inherit user group;
          argument = builtins.toJSON {
            providers = {
              dhinfra = {
                name = "DH Infra Graz";
                baseUrl = "https://api.dhinfra.uni-graz.at/v1";
                api = "openai-completions";
                apiKey = "DHINFRA_API_KEY";
                models = [
                  { id = "deepseek-v4.1-flash"; name = "DeepSeek V4.1 Flash"; }
                  { id = "glm-5.3-flash"; name = "glm-5.3-flash"; }
                ];
              };
              "acdh-v100" = {
                name = "ACDH V100";
                baseUrl = "https://llama.acdh-dev.oeaw.ac.at/v1";
                api = "openai-completions";
                apiKey = "ACDH_V100_API_KEY";
                models = [
                  { id = "unsloth/Qwen3.8-27B-GGUF:Q4_0"; name = "Qwen 3.8-27B (local)"; }
                ];
              };
            } // config.agents.extraPiProviders;
          };
        };

        # Rewritten at every boot, so that pi starts on agents.defaultModel and not on the
        # model picked in its last session: pi keeps that choice right here. The keys pi
        # writes itself (changelog version, installed extensions, thinking level) are lost
        # with it at every boot.
        "${home}/.pi/agent/settings.json"."f+" = {
          mode = "0600"; inherit user group;
          argument = builtins.toJSON {
            defaultProvider = lib.elemAt piDefault 0;
            defaultModel = lib.elemAt piDefault 1;
          };
        };
      };

    };
}

