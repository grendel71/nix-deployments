{
    pkgs ? import <nixpkgs> {
        config.allowUnfree = true;
        config.cudaSupport = true;
        config.cudaCapabilities = [ "6.1" ];
    },
}:
let
    cuda = pkgs.cudaPackages_12;
    cudaPackages = with cuda; [
        cuda_nvcc
        cuda_cudart
        cuda_profiler_api
        cuda_nvtx
        libcublas
        cuda_nvml_dev
        cuda_cccl
    ];
    # CMake expects the compiler, headers and libraries under one toolkit root.
    toolkit = pkgs.symlinkJoin {
        name = "saguaro-cuda-12";
        paths = pkgs.lib.concatMap (
            package: map (output: package.${output}) package.outputs
        ) cudaPackages;
    };
in
(pkgs.mkShell.override { stdenv = pkgs.gcc13Stdenv; }) {
    packages = with pkgs; [
        cmake
        ninja
        git
        python311 # Provides venv and the bundled ensurepip wheel.
        gcc13
        pkg-config
        curl
    ] ++ cudaPackages;

    shellHook = ''
        export CUDA_HOME=${toolkit}
        export CUDA_PATH="$CUDA_HOME"
        export CUDAToolkit_ROOT="$CUDA_HOME"
        # The pack builder's NumPy wheel loads the GNU C++ runtime.
        export LD_LIBRARY_PATH="/run/opengl-driver/lib:${cuda.cuda_cudart}/lib:${cuda.libcublas.lib}/lib:${pkgs.lib.getLib pkgs.gcc13.cc}/lib''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
        export CC=${pkgs.gcc13}/bin/gcc
        export CXX=${pkgs.gcc13}/bin/g++
        export TMPDIR=/var/lib/saguaro/tmp
        # Let ggml's CPU backend keep -march=native (the build only runs on this
        # node): the n-gram table and CPU-side work use AVX2 / FMA.
        export NIX_ENFORCE_NO_NATIVE=0
    '';
}
