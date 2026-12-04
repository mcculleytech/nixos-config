{ lib, ... }:
let
  # nixpkgs removed scripted initrd, and with it boot.initrd.systemd.enable.
  # The option survives as a "removed" stub that throws if anything defines it,
  # so it cannot be probed for — a mkIf false defines nothing and never touches it.
  # Flip to true in the SAME commit that bumps nixpkgs past the removal.
  initrdOptionRemoved = false;
in
{
  boot.initrd.systemd.enable = lib.mkIf (!initrdOptionRemoved) true;
}
