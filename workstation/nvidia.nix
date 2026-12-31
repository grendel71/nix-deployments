{
    config,
    lib,
    pkgs,
    ...
}:
# The host NVIDIA driver, only when the host keeps the GPUs (see vfio.nix).
{
    config = lib.mkIf (config.workstation.gpu.mode == "host") {
        nixpkgs.config.allowUnfree = true;
        hardware.graphics.enable = true;
        services.xserver.videoDrivers = [ "nvidia" ];

        hardware.nvidia = {
            open = false;
            modesetting.enable = true;
            nvidiaPersistenced = true;
            package = config.boot.kernelPackages.nvidiaPackages.legacy_580;
        };
    };
}
