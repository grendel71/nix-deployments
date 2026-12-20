"""Build a Strata tuning config from a baseline and JSON overrides."""

import argparse
import json
from pathlib import Path


def override_args(args, overrides):
    pending = dict(overrides)
    result = []

    def replacement(flag, value):
        if value is None:
            return []
        if value is True:
            return [flag]
        if isinstance(value, (str, int, float)) and not isinstance(value, bool):
            return [flag, str(value)]
        raise ValueError(f"{flag}: use a string, number, true for a switch, or null to remove")

    for flag in overrides:
        if not flag.startswith("--") or flag == "--" or "=" in flag or any(c.isspace() for c in flag):
            raise ValueError(f"expected a long flag such as --prefill, got {flag!r}")

    index = 0
    while index < len(args):
        token = args[index]
        flag, equals, _ = token.partition("=")
        if not flag.startswith("--") or flag not in overrides:
            result.append(token)
            index += 1
            continue
        if flag in pending:
            result.extend(replacement(flag, pending.pop(flag)))
        index += 1
        if not equals and index < len(args) and not args[index].startswith("--"):
            index += 1

    for flag, value in pending.items():
        result.extend(replacement(flag, value))
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("base", type=Path)
    parser.add_argument("overrides", type=Path)
    parser.add_argument("out", type=Path)
    args = parser.parse_args()
    try:
        config = json.loads(args.base.read_text(encoding="utf-8"))
        overrides = json.loads(args.overrides.read_text(encoding="utf-8"))
        config.update(overrides.get("config", {}))
        config["args"] = override_args(config.get("args", []), overrides.get("args", {}))
        config["env"] = {**config.get("env", {}), **overrides.get("env", {})}
        config.update(host="127.0.0.1", port=8090)
        args.out.write_text(json.dumps(config, indent=2) + "\n", encoding="utf-8")
    except (OSError, AttributeError, TypeError, ValueError) as error:
        parser.error(str(error))


if __name__ == "__main__":
    main()
