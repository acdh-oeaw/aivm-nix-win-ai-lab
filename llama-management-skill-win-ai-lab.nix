{ config, lib, pkgs, ... }:

let
  cfg = config.llamaServer;

  # Loading a 20+ GB GGUF from D: (drvfs) takes minutes on a cold cache, and the agent
  # calling llama-manage may be the one running on that very model: it has to wait.
  startTimeout = 300;

  llamaManage = pkgs.writeShellScriptBin "llama-manage" ''
    set -euo pipefail

    unit=llama-server
    args_file=${cfg.argsFile}
    health=http://127.0.0.1:${cfg.port}/health

    effective_args() {
      if [ -r "$args_file" ]; then cat "$args_file"; else echo '${cfg.defaultArgs}'; fi
    }

    healthy() { ${pkgs.curl}/bin/curl -sf "$health" >/dev/null; }

    wait_healthy() {
      i=0
      while [ "$i" -lt ${toString startTimeout} ]; do
        if healthy; then return 0; fi
        if ! systemctl --user is-active --quiet "$unit"; then return 1; fi
        sleep 1
        i=$((i + 1))
      done
      return 1
    }

    # Start or restart, and return only once the server answers again: an agent running
    # on the local model itself has no way to issue a second command in between.
    up() {
      systemctl --user "$1" "$unit" || true
      if wait_healthy; then
        echo "llama-server up with: $(effective_args)"
        return 0
      fi
      echo "llama-server is not healthy:" >&2
      journalctl --user -u "$unit" -n 20 --no-pager >&2 || true
      return 1
    }

    # $1 holds a copy of the previous arguments, empty if there were none. The new ones
    # are already in place; undo them if the server does not come back with them.
    apply() {
      if up restart; then return 0; fi
      echo "rolling the arguments back" >&2
      if [ -s "$1" ]; then mv "$1" "$args_file"; else rm -f "$args_file"; fi
      up restart >&2 || echo "the rollback failed too; try: llama-manage reset" >&2
      return 1
    }

    backup_args() {
      b="$(mktemp)"
      if [ -r "$args_file" ]; then cat "$args_file" > "$b"; fi
      echo "$b"
    }

    case "''${1-status}" in
      status)
        systemctl --user --no-pager status "$unit" || true
        echo "args: $(effective_args)"
        if healthy; then echo "health: ok"; else echo "health: not responding"; fi
        ;;
      args) effective_args ;;
      models) find ${cfg.modelsDir} -type f -name '*.gguf' | sort ;;
      logs) journalctl --user -u "$unit" -n "''${2-50}" --no-pager ;;
      start) up start ;;
      restart) up restart ;;
      stop)
        systemctl --user stop "$unit"
        echo "llama-server stopped; llama-manage start brings it back"
        ;;
      set)
        shift
        [ "$#" -gt 0 ] || { echo "usage: llama-manage set <llama-server arguments>" >&2; exit 2; }
        b="$(backup_args)"
        mkdir -p "$(dirname "$args_file")"
        echo "$*" > "$args_file.new"
        mv "$args_file.new" "$args_file"
        apply "$b"
        rm -f "$b"
        ;;
      reset)
        b="$(backup_args)"
        rm -f "$args_file"
        apply "$b"
        rm -f "$b"
        ;;
      *)
        echo "usage: llama-manage [status|args|models|logs|start|stop|restart|set <args>|reset]" >&2
        exit 2
        ;;
    esac
  '';

  llamaManagementSkill = ''
    ---
    name: llama-management
    description: Use when the local llama.cpp server of this VM has to be stopped, started, restarted or reconfigured - a different model or GGUF loaded, context size, GPU layers, sampling or any other llama-server argument changed, or VRAM freed.
    ---

    This VM runs llama.cpp as the systemd user service `llama-server`, started at boot with
    the default model `${cfg.defaultModel}`. It serves an OpenAI-compatible API at
    http://127.0.0.1:${cfg.port}/v1; opencode and pi offer it as provider `llamacpp`. The
    service belongs to the user `agent` you are running as, so managing it needs no root.

    It offers these model ids, and `${cfg.alias}` for the default one:

    ${lib.concatStringsSep ", " (map (id: "`${id}`") (lib.attrNames cfg.models))}

    To use another one of them, just request its id: the server unloads the current model
    and loads that one, which can take minutes. No `llama-manage` needed. Only one model is
    loaded at a time, so do not alternate between ids.

    Use `llama-manage`:

    - `llama-manage status` - unit state, the arguments in effect, health
    - `llama-manage models` - the GGUFs available under ${cfg.modelsDir}
    - `llama-manage set <args>` - replace the llama-server arguments and restart; needed
      only for a GGUF without an id, or for other settings than the configured ones
    - `llama-manage reset` - back to the configured default arguments and restart
    - `llama-manage restart` / `start` / `stop`
    - `llama-manage logs [n]` - last n journal lines

    Example, loading a model with a smaller context:

        llama-manage set -m ${cfg.modelsDir}/<folder>/<model>.gguf -ngl 99 -c 16384 --jinja

    ## Rules

    - Never `stop` the server while you are yourself running on a `llamacpp` model: you
      would kill the engine that is executing your own turn and could not issue the `start`
      afterwards. `stop` is for freeing VRAM when you run on a cloud model. `set`, `reset`,
      `restart` and `start` are safe - each is a single command that returns only once the
      server answers again (it waits up to ${toString startTimeout} seconds; loading a
      large GGUF from D: is slow).
    - `set` replaces all arguments at once; it does not merge with the current ones. Pass
      `-m <path>` every time, `llama-manage args` shows what is in effect now.
    - If the server does not come up with the new arguments, `set` restores the previous
      ones automatically and prints the journal. Nothing to repair by hand.
    - `--alias`, `--host` and `--port` are appended by the service and cannot be changed
      from here. A model loaded with `set -m` is the only one until `reset`: it answers to
      `${cfg.alias}` and, whatever their name says, to all the other ids too.
    - The arguments go into a file verbatim, as plain words: no quotes, no shell expansion,
      no paths containing spaces.
    - The context window the agents advertise stays the configured one, ${cfg.context}
      tokens for most ids. Lowering `-c` below that makes long requests fail instead of
      being refused by the client; say so when you do it.
    - One model at a time, the GPU is shared with nothing else; `nvidia-smi` shows VRAM.
    - The override lives in the agent's home and therefore survives a reboot of this VM,
      but not the VM itself. Tell the user to change `llamaServer.defaultModel` in the nix
      config when a different model should be the one loaded at boot, or to add to
      `llamaServer.models` when one should get an id.
  '';
in
{
  config = {
    environment.systemPackages = [ llamaManage ];

    agentSkills."llama-management" = llamaManagementSkill;
  };
}
