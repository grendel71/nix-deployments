import json
import re
import subprocess
import sys
from pathlib import Path

root = Path("/var/lib/saguaro/eval")
setup_log = (root / "setup-ud-reuse.log").read_text()
matches = re.findall(r"^  \[ok\] config: (.+\.json)$", setup_log, re.MULTILINE)
if len(matches) != 1:
    raise SystemExit(f"Expected exactly one configuration from setup, got {matches!r}")
source = Path(matches[0])
config = json.loads(source.read_text())
assert config["exe"] == "/var/lib/saguaro/src/build-eval/qfn/saguaro-qfn"
assert config["gpu"] == [0, 1] and config["parallel"] == 2
assert config["args"][config["args"].index("--max-context") + 1] == "65536"
assert config["args"][config["args"].index("--resident-budget-gib") + 1] == "12"
assert "--mtp" in config["args"]
config["reasoning_effort"] = "off"
config["log"] = str(root / "saguaro-ud-iq3_xxs.log")
with_draft = root / "saguaro-ud-iq3_xxs.json"
with_draft.write_text(json.dumps(config, indent=2) + "\n")
subprocess.run([sys.executable, str(root / "make-nodraft.py"), str(with_draft),
                str(root / "saguaro-ud-iq3_xxs-nodraft.json")], check=True)
print(source)
