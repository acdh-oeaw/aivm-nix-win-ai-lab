
{ config, lib, pkgs, ... }:

let
  user = config.userSeparation.user;
  group = config.users.users.${user}.group;
  home = config.users.users.${user}.home;

  skillsTree = pkgs.runCommand "agent-skills" { } ''
    mkdir -p "$out"
    ${lib.concatStringsSep "\n" (lib.mapAttrsToList
      (name: body:
        ''mkdir -p "$out/${name}"''
        + "\n" + ''cp ${pkgs.writeText "skill-${name}.md" body} "$out/${name}/SKILL.md"'')
      config.agentSkills)}
  '';

  skillLinks = lib.mapAttrsToList (name: _: {
    "${home}/.agents/skills/${name}"."L+".argument = "${skillsTree}/${name}";
    "${home}/.claude/skills/${name}"."L+".argument = "${skillsTree}/${name}";
  }) config.agentSkills;

  aivmUsageSkill = ''
    ---
    name: aivm-usage
    description: Use when the user asks about this VM - what it is, the variants, the shared folder, tools, LLM API authentication, root access, updating or customizing it.
    ---

    AIVM is a disposable, sandboxed VM for coding agents, built by
    https://github.com/acdh-oeaw/aivm; the guest OS is NixOS. Three variants exist: linux
    (Incus), win (WSL2) and win_ai_lab (WSL2 with NVIDIA GPU passthrough and a local
    llama.cpp server). Full documentation lives in README.md of that repo; fetch it from
    the network with curl or your web tool when the quick reference below is not enough,
    e.g. for the exact pre-built image install commands.

    ## Quick reference

    - Shared folder: /mnt/aivm is the only folder shared with the host and the only place
      user data belongs (host side: ~/aivm on Linux, C:\Users\<YOUR_USER>\aivm on
      Windows). Everything else inside the VM is disposable. Do user work in /mnt/aivm and
      put results back into it.
    - IO across the share is slow on Windows hosts, often two orders of magnitude for many
      small files: keep heavy file processing inside the VM and exchange data through a git
      remote instead of the share.
    - Agents: claude, codex, opencode and pi are pre-configured. Codex and Claude Code can
      log in interactively; provider tokens also work (below).
    - LLM API tokens: set DHINFRA_API_KEY (used by opencode and pi) and/or
      CLAUDE_CODE_OAUTH_TOKEN (claude) by appending an export line to /home/agent/.profile
      inside the VM, or by putting them into scripts/.env on the host for fresh builds.
      Never store tokens elsewhere or commit them.
    - Privileges: agents run as the unprivileged user agent with no path to root. Root is
      only needed for the human when they ask for it: on Windows hosts wsl -d aivm -u root;
      on Linux hosts enter the VM and exit the first (agent) shell to land in a root shell.
    - Default tools include uv, python, npm, podman and distrobox.
    - The VM rebuilds itself on every boot (nixos-rebuild switch from /etc/nixos). Live
      edits to /etc/nixos are root-only and experimental; permanent customization means
      forking the nix config repo (per variant) or this build repo and pointing the VM or
      the build scripts at the fork - see README sections how to build and adapt a VM and
      customize.
    - The user remains responsible for everything the agent does; point this out when the
      requested work carries corresponding risk.
  '';
in
{
  options.agentSkills = lib.mkOption {
    type = lib.types.attrsOf lib.types.lines;
    default = { };
    description = ''
      Agent skills shared by every installed agent, keyed by skill id
      (lowercase kebab-case); each value is the SKILL.md content. Rendered into
      one store tree and linked into ~/.agents/skills, which pi, codex and
      opencode read natively, and per skill into ~/.claude/skills for Claude
      Code, which has no ~/.agents/skills discovery.
    '';
  };

  config = {
    agentSkills."aivm-usage" = aivmUsageSkill;

    systemd.tmpfiles.settings."10-agent-skills" = lib.mkMerge ([
      {
        "${home}/.agents".d = { mode = "0700"; inherit user group; };
        "${home}/.agents/skills".d = { mode = "0700"; inherit user group; };
        "${home}/.claude".d = { mode = "0700"; inherit user group; };
        "${home}/.claude/skills".d = { mode = "0700"; inherit user group; };
      }
    ] ++ skillLinks);
  };
}
