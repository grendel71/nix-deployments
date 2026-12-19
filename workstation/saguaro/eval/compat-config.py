import json
import shutil
import sys
from pathlib import Path

source, dest = map(Path, sys.argv[1:3])
config = json.loads(source.read_text())
args = config["args"]
state = dest.with_suffix(".state")
state.mkdir(exist_ok=True)
sessions = state / "sessions"
sessions.mkdir(exist_ok=True)
args[args.index("--session-dir") + 1] = str(sessions)
profile = Path(args[args.index("--expert-profile") + 1])
test_profile = state / profile.name
shutil.copyfile(profile, test_profile)
for flag in ("--expert-profile", "--expert-profile-save"):
    args[args.index(flag) + 1] = str(test_profile)
config["log"] = str(dest.with_suffix(".log"))
for entry in sys.argv[3:]:
    key, value = entry.split("=", 1)
    if key == "parallel":
        config[key] = int(value)
    elif key.startswith("--"):
        if key in args:
            args[args.index(key) + 1] = value
        else:
            args.extend([key, value])
    else:
        config["env"][key] = value
dest.write_text(json.dumps(config, indent=2) + "\n")
