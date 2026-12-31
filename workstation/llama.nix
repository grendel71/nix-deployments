{
    config,
    lib,
    pkgs,
    ...
}:
let
    # nixpkgs' llama-cpp (b9190) predates Qwen4 support (ggml-org/llama.cpp#33626,
    # merged 2026-12-03), so build a release that has it.
    llamaCuda = (pkgs.llama-cpp.override {
        cudaSupport = true;
        # CUDA 13 drops Pascal (GTX 1070 = sm_61); stay on 12.x
        cudaPackages = pkgs.cudaPackages_12;
    }).overrideAttrs (old: rec {
        version = "1.2.0";
        src = pkgs.fetchFromGitHub {
            owner = "ggml-org";
            repo = "llama.cpp";
            tag = "v${version}";
            hash = "sha256-dxhLLqhme7PI0HYjNCG+wWHeNPHSSjJqzazTp1inWiw=";
            leaveDotGit = true;
            postFetch = old.src.postFetch;
        };
        # Release 1.2.0 moved the web UI to ui/ (monorepo) and builds it only
        # with LLAMA_BUILD_UI (default OFF), so drop nixpkgs' npm UI build.
        npmDeps = null;
        npmDepsHash = null;
        nativeBuildInputs = builtins.filter
            (p: !(lib.hasInfix "npm-config-hook" (p.name or "")) && (p.pname or "") != "nodejs")
            old.nativeBuildInputs;
        # 1.2.0's CUDA backend includes nvml.h
        buildInputs = old.buildInputs ++ [ pkgs.cudaPackages_12.cuda_nvml_dev ];
        # LLAMA_BUILD_NUMBER must be an integer (nixpkgs passes the version)
        cmakeFlags = old.cmakeFlags ++ [ "-DLLAMA_BUILD_NUMBER=1020" ];
        preConfigure = ''
            prependToVar cmakeFlags "-DLLAMA_BUILD_COMMIT:STRING=$(cat COMMIT)"
        '';
    });
    # Measured on 2x GTX 1070 (8 GB each), IQ3_XXS, q8_0/q4_0 KV cache.
    # Experts moved to RAM (-ncmoe / -ot) free VRAM for context but cost speed.
    #   profile  ctx     gen t/s  prompt t/s  experts in RAM
    #   agent    64K     ~33-37   ~680        none   (default; best for coding agents)
    #   fast     32K     ~37      ~820        none
    #   long     128K    ~24-28   ~350        layers 38-39
    #   xl       256K    ~16-17   ~155        layers 0-5, 34-39
    #   full     1M      ~7-8     ~20         all (-cmoe), q4_0 KV
    commonFlags = [
        "-ngl" "99" "--split-mode" "layer" "--tensor-split" "1,1"
        "-fa" "on" "--jinja" "--alias" "qwen4-35b"
        "--cache-reuse" "256" "--cache-ram" "8192"
    ];
    profiles = {
        agent = [ "-c" "65536" "-ub" "256" "-ctk" "q8_0" "-ctv" "q8_0" ];
        fast = [ "-c" "32768" "-ub" "512" "-ctk" "q8_0" "-ctv" "q8_0" ];
        long = [
            "-c" "131072" "-ub" "256" "-ctk" "q8_0" "-ctv" "q8_0"
            "-ot" "blk\\.3[8-9]\\.ffn_.*_exps\\.=CPU"
        ];
        xl = [
            "-c" "262144" "-ub" "256" "-ctk" "q8_0" "-ctv" "q8_0"
            "-ncmoe" "6" "-ot" "blk\\.3[4-9]\\.ffn_.*_exps\\.=CPU"
        ];
        full = [
            "-c" "1048576" "-ub" "64" "-b" "512" "-ctk" "q4_0" "-ctv" "q4_0"
            "--cpu-moe"
        ];
    };
in
{
    imports = [ ./strata.nix ];

    options.workstation.llama.engine = lib.mkOption {
        type = lib.types.enum [ "strata" "llama-cpp" "none" ];
        default = "strata";
        description = ''
            Which server holds the GPUs and answers on port 8080 (model id qwen4-35b).
            Only one fits in 2x 8 GB. strata: faster writing and parallel requests;
            llama-cpp: faster prompt reading, packaged in nixpkgs. See strata.nix.
            none: neither runs; the modules stay imported and the GPUs are left free.
        '';
    };

    options.workstation.llama.profile = lib.mkOption {
        type = lib.types.enum [ "agent" "fast" "long" "xl" "full" ];
        default = "agent";
        description = "Context/speed tradeoff for llama-server; see table in llama.nix.";
    };

    config = {
    nixpkgs.config = {
        allowUnfree = true;
        # GTX 1070 = compute capability 6.1; avoids building for every arch
        cudaCapabilities = [ "6.1" ];
    };

    # Community CUDA binary cache (verify URL/key before relying on it)
    nix.settings = {
        substituters = [ "https://cache.nixos-cuda.org" ];
        trusted-public-keys = [ "cache.nixos-cuda.org:74DUi4Ye579gUqzH4ziL9IyiJBlDpMRn9MBN8oNan9M=" ];
    };

    hardware.nvidia.nvidiaPersistenced = true;

    services.llama-cpp = {
        enable = config.workstation.llama.engine == "llama-cpp";
        package = llamaCuda;
        model = "/var/lib/llama-cpp/models/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf";
        host = "0.0.0.0";
        port = 8080;
        openFirewall = true;
        extraFlags = commonFlags ++ profiles.${config.workstation.llama.profile};
    };

    systemd.services.llama-cpp = lib.mkIf (config.workstation.llama.engine == "llama-cpp") {
        serviceConfig = {
            SupplementaryGroups = [ "video" "render" ];
            LimitMEMLOCK = "infinity";
            # nixpkgs default is RestartSec=300: a crash would mean 5 minutes of downtime.
            RestartSec = lib.mkForce 5;
            OOMScoreAdjust = -500;
        };
    };

    # Keep the n-gram table (read from disk per token) fully in page cache, and drop
    # the 14.5 GB model file from cache: its weights live in VRAM, so caching it just
    # wastes RAM and evicts the n-gram table.
    systemd.services.llama-cpp-cache = lib.mkIf (config.workstation.llama.engine == "llama-cpp") {
        description = "Pin llama.cpp n-gram table in page cache";
        wantedBy = [ "llama-cpp.service" ];
        after = [ "llama-cpp.service" ];
        partOf = [ "llama-cpp.service" ];
        serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStartPre = "${pkgs.coreutils}/bin/sleep 90"; # let the model finish loading
        };
        script = ''
            d=/var/lib/llama-cpp/models
            ${pkgs.vmtouch}/bin/vmtouch -e "$d"/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf
            ${pkgs.vmtouch}/bin/vmtouch -t "$d"/ngram/Qwen4-35B-A3B-ngram-Q8_0.gguf
        '';
    };
    # Prefer keeping file cache (the table) over anonymous memory.
    boot.kernel.sysctl."vm.vfs_cache_pressure" = 50;

    systemd.tmpfiles.rules = [
        "d /var/lib/llama-cpp/models 0755 root root -"
    ];

    environment.systemPackages = [
        llamaCuda
        pkgs.nvtopPackages.nvidia
    ];
    };
}
