import json
from pathlib import Path

import saguaro

build = saguaro.ROOT / "build-eval"
engine = build / "qfn" / "saguaro-qfn"


def use_pinned_qfn(args, pc, llama, target):
    meta = json.loads((build / "QFN-BUILD.json").read_text())
    if target != saguaro.QFN_TARGET or pc.get("backend") != "cuda" or not engine.is_file():
        raise SystemExit("Expected the existing CUDA QFN evaluation engine")
    if target not in meta["targets"] or meta["archs"] != pc["archs"] or Path(meta["llama"]) != llama:
        raise SystemExit("The evaluation engine does not match the requested toolchain")
    saguaro.step(4, "the engine")
    saguaro.ok(f"using the pinned Task 2 build: {engine}")
    return meta


saguaro.build_step = use_pinned_qfn
saguaro.qfn_exe = lambda: engine
raise SystemExit(saguaro.main())
