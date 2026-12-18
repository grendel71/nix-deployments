{
    config,
    lib,
    pkgs,
    ...
}:
let
    llamaCuda = pkgs.llama-cpp.override {
        cudaSupport = true;
        # CUDA 13 drops Pascal (GTX 1070 = sm_61); stay on 12.x
        cudaPackages = pkgs.cudaPackages_12;
    };
in
{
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
        enable = true;
        package = llamaCuda;
        model = "/var/lib/llama-cpp/models/model.gguf";
        host = "0.0.0.0";
        port = 8080;
        openFirewall = true;
        extraFlags = [
            "-ngl" "99"
            "--split-mode" "layer"
            "--tensor-split" "1,1"
            "-c" "8192"
        ];
    };

    systemd.services.llama-cpp.serviceConfig = {
        SupplementaryGroups = [ "video" "render" ];
        LimitMEMLOCK = "infinity";
    };

    systemd.tmpfiles.rules = [
        "d /var/lib/llama-cpp/models 0755 root root -"
    ];

    environment.systemPackages = [
        llamaCuda
        pkgs.nvtopPackages.nvidia
    ];
}
