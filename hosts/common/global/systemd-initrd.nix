{ lib, options, ... }:
# nixpkgs removed scripted initrd, and with it the `boot.initrd.systemd.enable`
# option — systemd initrd is now the only mode. Set it only on pins that still
# declare the option, so this tree evaluates against both the old and new lock.
lib.mkIf ((options.boot.initrd.systemd.enable or null) != null) {
  boot.initrd.systemd.enable = true;
}
