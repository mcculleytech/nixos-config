{inputs, ...}:

{
  imports = [inputs.rex.nixosModules.default];

  # One shared server per host, run as the `rex` account, reachable over
  # /run/rex/server.sock; members of the `rex` group can connect. Clients come
  # in over SSH (ssh://alex@<host>), so nothing else is exposed.
  services.rex.enable = true;

  # The module would also want programs.ssh.enable = true for its SSH fallback;
  # that option does not exist in this nixpkgs pin, so the module warns instead
  # and the fallback is set up on demand with `rex terminfo setup`.
}
