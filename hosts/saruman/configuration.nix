{ inputs, config, pkgs, lib,  ... }: {
  imports =
    [
      ./hardware-configuration.nix
      ../common/global
      ../common/optional
      ../common/optional/roles/server
      ../common/optional/roles/workstation
      ../../disko/saruman.nix
    ];

  # module enable
  docker.enable = true;
  nvidia.enable = true;
  opengl.enable = true;
  jellyfin.enable = true;
  subgen.enable = true;   # Whisper subtitles for Jellyfin (localhost:9000)
  octoprint.enable = true;
  ollama.enable = true;
  llama-cpp.enable = true;  # llama-server, Qwen4-35B-A3B on 127.0.0.1:8089 (Open WebUI)
  steam.enable = true;
  gamescope.enable = true;  # GPU-side compositor; host is headless on xorgxrdp
  immich.enable = true;
  open-webui.enable = true;
  paperless.enable = true;
  kde.enable = true;
  bluetooth.enable = true;
  kokoro.enable = true;
  firecrawl.enable = true;  # self-hosted scrape/crawl API on :3002 (podman stack)
  sysreptor.enable = true;  # self-hosted pentest reporting on :8095 (podman stack)
  speaches.enable = true;  # GPU-accelerated Whisper STT (OpenAI-compatible) on tailnet :8000
  netbootxyz.enable = true;  # PXE/ProxyDHCP netboot.xyz (Debian/NixOS/Windows) + web UI :3000
  auto-deploy.enable = true;
  tailscale-server.enable = true;
  lab.nas-backups.enable = true;  # NFS-mounted /mnt/nas-backups for off-host backups
  harmonia.enable = true;  # LAN binary cache serving saruman's /nix/store on :5000
  obsidian-backup.enable = true;   # daily rsync of /home/alex/obsidian → NAS
  obsidian-headless.enable = true;


  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  networking.interfaces.enp5s0.wakeOnLan.enable = true;

  # networkmanager.nix masks NetworkManager-wait-online globally because nm-online
  # can report a spurious exit 4 when NM restarts mid-switch — on the assumption
  # that "nothing depends on this service". That is no longer true here: saruman
  # mounts NFS from truenas at boot and dnsmasq binds enp5s0 with
  # bind-interfaces. With the service masked, network-online.target is reached
  # milliseconds after network.target, so both raced the link and failed:
  #   mount.nfs4: Network is unreachable for 10.1.8.4:/mnt/billthepony/backups
  #   dnsmasq: unknown interface enp5s0
  # Re-enable it on this host only — the laptops/VMs keep the global setting.
  systemd.services.NetworkManager-wait-online.enable = lib.mkForce true;

  # ─── Headless gaming session ──────────────────────────────────────────────
  # saruman has no monitor, so SDDM parks at the greeter forever and nothing
  # ever renders on the 1080 Ti — games land on the xorgxrdp software
  # framebuffer via the :10 RDP session (~160ms/frame, GPU at 1%). Paired with
  # the synthetic EDID in nvidia.nix (DFP-0 forced "connected"), autologin
  # brings up a real plasmax11 session on seat0 so Steam Remote Play captures
  # a GPU-backed display.
  # Tradeoff: console/IPMI access lands in an unlocked desktop as alex.
  services.displayManager.autoLogin = {
    enable = true;
    user = "alex";
  };

  # SDDM defaults to a Wayland greeter, which only searches wayland-sessions/
  # (plasma.desktop). defaultSession is plasmax11, which lives in xsessions/,
  # so autologin silently fails and drops back to the greeter. Force the X11
  # greeter so SDDM reads xsessions/ — and so it starts an Xorg on the GPU.
  services.displayManager.sddm.wayland.enable = false;

  # Autologin fires once when display-manager starts and never again, because
  # SDDM writes Relogin=false by default. Any time the seat0 session ends the
  # box drops to a greeter — and being headless, nobody is there to answer it,
  # so :0 stays dead until someone restarts display-manager over SSH.
  services.displayManager.sddm.settings.Autologin.Relogin = true;

  # No sleep, ever. Giving seat0 a real Plasma session (above) also started KDE
  # PowerDevil, which suspended the box after ~65 min idle on 2026-08-20 at
  # 12:50:59 — it vanished from the network for seven hours while still "up"
  # (25d uptime, no reboot), and only came back via a Wake-on-LAN packet sent
  # from phantom on the same L2 segment. saruman hosts Jellyfin, Immich,
  # Paperless, Gitea, ollama and the tailnet dashboard; it must never suspend.
  # Masking the targets blocks every path — PowerDevil, logind idle, and a
  # stray `systemctl suspend` alike — rather than trusting one desktop setting.
  systemd.targets = {
    sleep.enable = false;
    suspend.enable = false;
    hibernate.enable = false;
    hybrid-sleep.enable = false;
  };

  environment.systemPackages = with pkgs; [
    unstable.nvidia-docker
    unstable.flameshot
    unstable.zrok
  ];

  # virtualisation.docker = {
  #   enableNvidia = true;
  # };

  networking.hostName = "saruman";
  networking.networkmanager.enable = true;

  # ─── Podman storage on the big disk ───────────────────────────────────────
  # Relocate podman's graphroot to encryptedHome (/home, 932GB) instead of
  # encryptedRoot (the 233GB NVMe shared with /nix). Without this, container
  # image weight (Kokoro 13.7GB + whatever else) competes with the Nix store
  # for the small disk — caused the 2026-05-26 disk-full cascade where a
  # deploy storm couldn't recover even with manual GC.
  #
  # /home is on a separate LUKS+btrfs disk, not subject to impermanence, so
  # the new graphroot persists across reboots naturally — no /persist binds
  # needed. runroot stays in /run (tmpfs) per upstream default; it's
  # ephemeral runtime state and small.
  #
  # Migration: stop podman-*.service, rsync /var/lib/containers/storage/ to
  # /home/podman/storage/, deploy, services restart reading new path.
  virtualisation.containers.storage.settings.storage = {
    driver = "overlay";
    graphroot = "/home/podman/storage";
    runroot = "/run/containers/storage";
  };
  systemd.tmpfiles.rules = [
    "d /home/podman 0700 root root -"
    "d /home/podman/storage 0700 root root -"
  ];

  time.timeZone = "America/Chicago";

  services.pulseaudio.enable = false;
  security.rtkit.enable = true;
  services.pipewire = {
    enable = true;
    alsa.enable = true;
    # alsa.support32Bit = true; # disabled — pulls i686 nodejs via npm-config-hook causing build stalls
    pulse.enable = true;
  };

  programs.dconf.enable = true;

 # https://nixos.wiki/wiki/FAQ/When_do_I_update_stateVersion
  system.stateVersion = "24.05";

}
