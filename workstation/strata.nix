{
    config,
    lib,
    pkgs,
    ...
}:
# Strata (github.com/Niko1221/Strata) serving Qwen4-35B-A3B on the 2x GTX 1070.
#
# The engine is a source build outside the Nix store (experimental Pascal path,
# CUDA 12, sm_61, q4_lite geometry): workstation/strata/build.sh builds
# /var/lib/strata/src/build-eval/strata from a pinned commit, and
# workstation/strata/eval/prepare-gsq.sh writes the pack, trunk view, expert
# profile and MTP runtime under /var/lib/strata/models. This module only runs it.
# Measured (2026-12-19, 64K, 2 slots, MTP): decode 53.5 t/s, 8K prompt 552 t/s,
# 2 at once 70.3 t/s; see workstation/bench/RESULTS.md.
let
    cfg = config.workstation.llama;
    dir = "/var/lib/strata";
    models = "${dir}/models";
    llamaModels = "/var/lib/llama-cpp/models";

    # The server's runtime packages (terminal/requirements.txt) from nixpkgs
    # instead of a pip venv.
    python = pkgs.python3.withPackages (ps: with ps; [
        numpy jinja2 regex pyyaml tqdm requests pillow psutil zstandard truststore
    ]);

    serverConfig = pkgs.writeText "strata-qwen4.json" (builtins.toJSON {
        exe = "${dir}/src/build-eval/strata";
        args = [
            "--pack" "${models}/pack-GSQ-RCO-IQ3_XXS"
            "--native" "${models}/trunk40-GSQ-RCO-IQ3_XXS.gguf"
            "--native-dense-gguf" "${models}/trunk40-GSQ-RCO-IQ3_XXS.gguf"
            "--ple-gguf" "${llamaModels}/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00002-of-00002.gguf"
            "--expert-profile" "${models}/expert-profile-40x256.bin"
            "--expert-cache" "auto"
            # Realistic prompt throughput rose 7.65% warm and 8.10% cold (workstation/strata/tune/RESULTS.md).
            "--prefill" "2048"
            "--vram-reserve-mib" "512"
            # 128K per slot; the newest 32K positions of each conversation stay in
            # VRAM, the rest of the int8 K/V (~10 KB/token) in pinned RAM.
            "--max-context" "131072"
            "--kv-resident" "32768"
            "--kv" "int8"
            "--ple-io" "direct"
            "--resident-budget-gib" "12"
            # Fixed RAM for parked conversations (the default sizes it from free
            # RAM, which competes with the n-gram table's page cache).
            "--conversation-cache-mib" "6144"
        ];
        cwd = "${dir}/src/terminal";
        tokenizer = "${models}/pack-GSQ-RCO-IQ3_XXS/tokenizer";
        # Same id as llama.cpp's --alias, so clients (Pi's models.json) need no change.
        model_name = "qwen4-35b";
        arch = "qwen4exp_q4_lite";
        reasoning_effort = "none";
        gpu = [ 0 1 ];
        layer_split = "auto";
        parallel = 2;
        qwen4_mtp = "${models}/mtp-rt-blk40";
        qwen4_mtp_mode = "on";
        qwen4_mtp_spec = 3;
        env = { };
    });
in
{
    config = lib.mkIf (cfg.engine == "strata") {
        systemd.services.strata = {
            description = "Strata inference server (Qwen4-35B-A3B)";
            wantedBy = [ "multi-user.target" ];
            after = [ "network-online.target" "nvidia-persistenced.service" ];
            wants = [ "network-online.target" ];
            unitConfig.ConditionPathExists = "${dir}/src/build-eval/strata";
            environment = {
                # The binary's RUNPATH resolves libcuda.so.1 to the toolkit's stub;
                # the driver's real library must come first.
                LD_LIBRARY_PATH = "/run/opengl-driver/lib";
                PYTHONUNBUFFERED = "1";
                TMPDIR = "${dir}/tmp";
                XDG_CACHE_HOME = "${dir}/cache";
            };
            serviceConfig = {
                ExecStart = lib.concatStringsSep " " [
                    "${python}/bin/python" "${dir}/src/terminal/serve/server.py"
                    "--engine" "strata" "--config" "${serverConfig}"
                    "--host" "0.0.0.0" "--port" "8080"
                ];
                WorkingDirectory = "${dir}/src/terminal";
                Restart = "on-failure";
                RestartSec = 10;
                # Pinned expert tier and K/V need page-locked RAM.
                LimitMEMLOCK = "infinity";
                OOMScoreAdjust = -500;
                TimeoutStartSec = 300;
                TimeoutStopSec = 60;
            };
        };

        # The engine links CUDA/GCC libraries from store paths only the build's
        # nix-shell produced; root them so garbage collection can't break it.
        systemd.services.strata-gcroots = {
            description = "GC roots for the Strata engine's runtime libraries";
            wantedBy = [ "strata.service" ];
            before = [ "strata.service" ];
            path = [ pkgs.glibc.bin pkgs.coreutils pkgs.gnugrep pkgs.gawk config.nix.package ];
            serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
            script = ''
                mkdir -p ${dir}/gcroots
                LD_LIBRARY_PATH= ldd ${dir}/src/build-eval/strata | awk '{print $3}' |
                    grep '^/nix/store/' | cut -d/ -f1-4 | sort -u | while read -r p; do
                    nix-store --add-root "${dir}/gcroots/$(basename "$p")" --realise "$p" >/dev/null
                done
            '';
        };

        networking.firewall.allowedTCPPorts = [ 8080 ];
    };
}
