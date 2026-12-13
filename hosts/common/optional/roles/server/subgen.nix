{ config, lib, ... }:
let
  hosts = config.lab.hosts;
  # Jellyfin's library paths (see its options.xml). Mounting the NFS shares at
  # these exact paths inside the container means webhook paths from Jellyfin
  # resolve as-is — no USE_PATH_MAPPING needed.
  tvPath     = "/persist/var/lib/jellyfin/tv-shows";
  moviesPath = "/persist/var/lib/jellyfin/movies";
in {

  options = {
    subgen.enable =
      lib.mkEnableOption "enables Subgen (Whisper subtitle generation for Jellyfin)";
  };

  config = lib.mkIf config.subgen.enable {

    # Jellyfin API key, used by Subgen to refresh item metadata after writing
    # an .srt so the subtitle shows up without a library rescan.
    sops.secrets.subgen_jellyfin_token = {
      sopsFile = ../../../../saruman/secrets.yaml;
    };
    sops.templates."subgen.env" = {
      content = "JELLYFIN_TOKEN=${config.sops.placeholder.subgen_jellyfin_token}\n";
      restartUnits = [ "podman-subgen.service" ];
    };

    virtualisation.oci-containers.containers.subgen = {
      image = "mccloud/subgen:cuda";
      # Localhost only: the API is unauthenticated (/asr accepts uploads) and
      # podman's DNAT bypasses nixos-fw, so allowedTCPPorts can't restrict it.
      # Jellyfin runs on this host and reaches it at http://localhost:9000.
      # Deliberately no Traefik/Blocky/homepage entry — nothing off-box needs it.
      ports = [ "127.0.0.1:9000:9000" ];
      volumes = [
        "/var/lib/subgen/models:/subgen/models"
        "/var/lib/jellyfin/tv-shows:${tvPath}"
        "/var/lib/jellyfin/movies:${moviesPath}"
      ];
      environment = {
        # The cuda image ships whisper.cpp (README: ~1.35x faster than
        # faster-whisper int8 on Pascal). Pascal has no fast fp16, which
        # whisper.cpp handles itself — no COMPUTE_TYPE needed (cf. speaches.nix).
        TRANSCRIBE_BACKEND = "whispercpp";
        WHISPER_MODEL = "large-v3-turbo";      # ~1.6 GB; English transcription only
        CONCURRENT_TRANSCRIPTIONS = "1";       # leave GPU headroom for NVENC/speaches/kokoro
        CLEAR_VRAM_ON_COMPLETE = "True";
        MODEL_PATH = "/subgen/models";         # also holds the persistent job queue
        WEBHOOK_PORT = "9000";
        # NFS squashes root; write .srt files as the share owner (the
        # tv-shows/ and movies/ dirs are 1003:1002).
        PUID = "1003";
        PGID = "1002";
        JELLYFIN_SERVER = "http://${hosts.saruman.ip}:8096";
        # One-time backlog sweep of both libraries on startup; new media comes
        # via the Jellyfin webhook. MONITOR is off: inotify doesn't see NFS changes.
        TRANSCRIBE_FOLDERS = "${tvPath}|${moviesPath}";
        MONITOR = "False";
        PROCESS_ADDED_MEDIA = "True";
        PROCESS_MEDIA_ON_PLAY = "True";
        # Never redo anything that already has English subs, embedded or external.
        SKIP_IF_INTERNAL_SUBTITLES_LANGUAGE = "eng";
        SKIP_IF_EXTERNAL_SUBTITLES_EXIST = "True";
        SUBTITLE_LANGUAGE_NAME = "eng";
        SHOULD_WHISPER_DETECT_AUDIO_LANGUAGE = "True";   # many rips have untagged audio
        DEBUG = "True";                                  # first-run troubleshooting; drop later
      };
      environmentFiles = [ config.sops.templates."subgen.env".path ];
      extraOptions = [ "--device" "nvidia.com/gpu=all" ];
    };

    # Hold the NFS automounts up for the container's lifetime (they're
    # automount units with a 600s idle timeout in jellyfin.nix).
    systemd.services.podman-subgen.unitConfig.RequiresMountsFor =
      [ "/var/lib/jellyfin/tv-shows" "/var/lib/jellyfin/movies" ];

    environment.persistence."/persist".directories = [
      { directory = "/var/lib/subgen"; user = "root"; group = "root"; mode = "0755"; }
    ];
    # Impermanence won't create the subdir; the container writes it as PUID 1003.
    systemd.tmpfiles.rules = [ "d /var/lib/subgen/models 0755 1003 1002 -" ];
  };
}
