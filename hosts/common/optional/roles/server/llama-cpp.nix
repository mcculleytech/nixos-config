{ pkgs, config, lib, inputs, ... }:
let
  # nixpkgs' llama-cpp lags upstream (b9190 on 26.05); router-mode presets
  # and these models need a much newer build (b13332).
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
    lib.mkEnableOption "llama.cpp router (tool + chat models on the 1080 Ti)";

  config = lib.mkIf config.llama-cpp.enable {
    # Fixed user so the weights can live on encryptedHome rather than the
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
      # Router mode: one endpoint, two models, swapped on demand. Both run
      # fully on the GPU at 128K; they can't be resident together (7.0 + 9.2
      # GB on an 11 GB card), so --models-max 1 unloads the idle one. Clients
      # pick by the "model" field. Swap: ~25 s cold to gemma, ~3 s back.
      # 2026-12-17 eval (14 tool cases x3 + needle tool calls at ~50K/~120K):
      #   nemotron-bolt-e4b  42/42, 45 tok/s gen, 1900 tok/s prompt, 7.0 GB
      #   ornith-1.5-9b      38/42, 37 tok/s,      670 tok/s,        9.5 GB
      #   qwen4-35b-a3b      ~14 tok/s with experts in RAM: retired.
      # 26.11 module: everything is a llama-server flag under `settings`;
      # the presets are rendered to an INI file ourselves.
      settings = {
        # Listen on all interfaces, but the firewall below only opens the port
        # on tailscale0, so the tailnet (http://saruman:8089/v1) and local Open
        # WebUI can reach it and the LAN can't. Binding to the tailscale IP
        # directly would race tailscaled at boot.
        host = "0.0.0.0";
        port = 8089; # 8080 is open-webui
        models-max = 1;
        models-preset = pkgs.writeText "llama-models.ini" (lib.generators.toINI { } {
          # Defaults for every model.
          "*" = {
            ngl = 99;
            # Fixed placement: --fit would size to whatever VRAM is free at load.
            fit = "off";
            c = 131072;
            ctk = "q8_0";
            ctv = "q8_0";
            # Big physical batch: ~3-10x faster prompt processing on Pascal.
            ub = 2048;
            b = 2048;
            np = 1;
            t = 8;
            fa = "on";
            jinja = true;
          };
          # Tool calling (default, loaded at boot). Gemma-4-arch 7.5B.
          "nemotron-bolt-e4b" = {
            model = "${modelDir}/small/Nemotron-Bolt-E4B-UD-Q6_K_XL.gguf";
            load-on-startup = true;
          };
          # General chat. Prompt processing drops off with depth (181 tok/s at
          # 60K), so long-document work is better on nemotron.
          "gemma-4-12b-qat" = {
            model = "${modelDir}/small/gemma-4-12B-it-qat-UD-Q4_K_XL.gguf";
            # No thinking for chat: "Ping" 2.7 s -> 0.9 s (it spent ~200
            # tokens reasoning before every reply). Nemotron keeps thinking.
            reasoning = "off";
          };
        });
      };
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
