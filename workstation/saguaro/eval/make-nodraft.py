import json
import shutil
import sys
from pathlib import Path

source, dest = map(Path, sys.argv[1:])
config = json.loads(source.read_text())
args = config["args"]
mtp = args.index("--mtp")
del args[mtp:mtp + 2]
config["installer"].pop("drafter", None)
state = dest.with_suffix(".state")
state.mkdir(exist_ok=True)
sessions = state / "sessions"
sessions.mkdir(exist_ok=True)
args[args.index("--session-dir") + 1] = str(sessions)
profile = Path(args[args.index("--expert-profile") + 1])
draftless_profile = state / profile.name
shutil.copyfile(profile, draftless_profile)
for flag in ("--expert-profile", "--expert-profile-save"):
    args[args.index(flag) + 1] = str(draftless_profile)
config["log"] = str(dest.with_suffix(".log"))
dest.write_text(json.dumps(config, indent=2) + "\n")
