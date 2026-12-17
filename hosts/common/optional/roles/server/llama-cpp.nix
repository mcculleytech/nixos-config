{ pkgs, config, lib, inputs, ... }:
let
  # nixpkgs' llama-cpp lags upstream (b9190 on 26.05); Qwen4 needs >= b12969.
  # Built from llama.cpp's own nix expression (pinned via the llama-cpp-src
  # flake input), CUDA 12 + sm_61 only: CUDA 13 dropped Pascal (see
  # ollama.nix), and a single arch keeps the nvcc build to ~10 min on saruman.
  cudaPkgs = import inputs.nixpkgs {
    localSystem = pkgs.stdenv.hostPlatform.system;
    config = {
      allowUnfree = true;
      cudaSupport = true;
      cudaCapabilities = [ "6.1" ];
      cudaEnableForwardCompat = false;
    };
    # Make CUDA 12 the default in this instance. Passing it via .override is
    # not enough: the package is first evaluated with the default set, and on
    # 26.11 that is 13.5, whose backendStdenv asserts on capability 6.1.
    overlays = [
      (final: _: {
        # llama.cpp's package.nix wants `cccl`; older nixpkgs only has `cuda_cccl`.
        cudaPackages = final.cudaPackages_12.overrideScope (_: prev: {
          cccl = prev.cccl or prev.cuda_cccl;
        });
      })
    ];
  };
  llamaPackages = cudaPkgs.callPackage "${inputs.llama-cpp-src}/.devops/nix/scope.nix" {
    llamaVersion = "13332";
  };
  llama-cpp = llamaPackages.llama-cpp.override { useCuda = true; };

  modelDir = "/home/llama-cpp/models";
in
{
  options.llama-cpp.enable =
    lib.mkEnableOption "llama.cpp server (Qwen4 on the 1080 Ti)";

  config = lib.mkIf config.llama-cpp.enable {
    # Fixed user so the 23 GB model can live on encryptedHome rather than the
    # impermanent root — same reasoning as ollama.nix.
    users.users.llama-cpp = {
      isSystemUser = true;
      group = "llama-cpp";
      home = "/home/llama-cpp";
      description = "llama.cpp server";
    };
    users.groups.llama-cpp = { };

    services.llama-cpp = {
      enable = true;
      package = llama-cpp;
      # Listen on all interfaces, but the firewall below only opens the port on
      # tailscale0, so the tailnet (http://saruman:8089/v1) and local Open WebUI
      # can reach it and the LAN can't. Binding to the tailscale IP directly
      # would race tailscaled at boot.
      host = "0.0.0.0";
      port = 8089; # 8080 is open-webui
      # UD-Q4_K_XL (36 GB): ~5-bit experts. Shard 2 (the 11.5 GB n-gram
      # per_layer_token_embd table) is byte-identical across Unsloth quants
      # <= Q4, so it is hardlinked rather than re-downloaded. 2026-12-16 eval:
      # 27/27 tool calls, needle tool-call passes at ~50K and ~184K tokens.
      model = "${modelDir}/qwen4/Qwen4-35B-A3B-UD-Q4_K_XL-00001-of-00002.gguf";
      extraFlags = [
        "-ngl" "99"
        # All routed experts in system RAM (A3B: ~1B active expert params per
        # token, so CPU decode is fine). GPU holds attention/SSM/shared expert
        # + KV: ~8.2 GB at 256K, leaving ~2 GB for subgen/Jellyfin. Keeping 4
        # layers' experts on GPU (--n-cpu-moe 37) gains only ~1.5 tok/s and
        # leaves ~300 MB free. --fit is avoided on purpose: it sizes to
        # whatever VRAM happens to be free at start.
        "--cpu-moe"
        "-fa" "on"
        # Hybrid model (only 10/41 layers full attention, compressed KV), so
        # 256K costs ~1 tok/s vs 128K. ~14 tok/s gen shallow, ~9 at 184K.
        "-c" "262144"
        "-ctk" "q8_0"
        "-ctv" "q8_0"
        # Big physical batch: prompt processing 30-98 -> 580-850 tok/s.
        "-ub" "2048"
        "-b" "2048"
        "-np" "1"
        "-t" "8"
        "--jinja"
        "--alias" "qwen4-35b-a3b"
        # MTP speculative decoding (--spec-type draft-mtp) tested: 80%
        # acceptance but 15 -> 9 tok/s here (CPU-resident experts), so off.
        # Unload weights after 10 min idle so Jellyfin/Immich/Ollama get the
        # GPU back; the next request reloads them.
        "--sleep-idle-seconds" "600"
      ];
    };

    networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ 8089 ];

    systemd.services.llama-cpp.serviceConfig = {
      DynamicUser = lib.mkForce false;
      User = "llama-cpp";
      Group = "llama-cpp";
      PrivateUsers = lib.mkForce false;
      # Upstream hides /home entirely; expose only the model dir, read-only.
      ProtectHome = lib.mkForce "tmpfs";
      BindReadOnlyPaths = [ modelDir ];
      # The CUDA driver maps W+X pages.
      MemoryDenyWriteExecute = lib.mkForce false;
      RestartSec = lib.mkForce 30;
    };

    systemd.tmpfiles.rules = [
      "d /home/llama-cpp 0700 llama-cpp llama-cpp -"
      "d ${modelDir} 0700 llama-cpp llama-cpp -"
      # Z = recursive chown, for weights copied in as another user.
      "Z ${modelDir} 0700 llama-cpp llama-cpp -"
    ];
  };
}
