{ config, lib, ... }:

{
  environment.interactiveShellInit = ''
    if [ -d /mnt/aivm ] && { [ "$PWD" = "$HOME" ] || [ "$PWD" = / ]; }; then
      cd /mnt/aivm
    fi
  '';
}
