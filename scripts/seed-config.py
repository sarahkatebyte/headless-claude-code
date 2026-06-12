#!/usr/bin/env python3
"""
seed-config.py [working-dir] [--home HOME_DIR]

Pre-seed ~/.claude.json to bypass CC's first-run interactive prompts:
  - hasCompletedOnboarding: skips theme picker and welcome screen
  - hasTrustDialogAccepted: skips the per-directory trust dialog

Usage:
  python3 scripts/seed-config.py /path/to/repo
  python3 scripts/seed-config.py /path/to/repo --home /home/ccuser
  python3 scripts/seed-config.py  # uses cwd and $HOME

Existing config is preserved and merged — this won't clobber other settings.
"""

import argparse
import json
import os
import sys


def seed(working_dir: str, home_dir: str) -> None:
    config_path = os.path.join(home_dir, ".claude.json")

    config = {}
    if os.path.exists(config_path):
        try:
            with open(config_path) as f:
                config = json.load(f)
            print(f"[seed-config] Found existing config at {config_path}")
        except (json.JSONDecodeError, OSError) as e:
            print(f"[seed-config] WARNING: could not read existing config ({e}), starting fresh")

    # Mark onboarding complete (skips theme picker + welcome screen)
    config["hasCompletedOnboarding"] = True

    # Mark trust accepted for the working directory
    config.setdefault("projects", {})[working_dir] = {
        "hasTrustDialogAccepted": True
    }

    with open(config_path, "w") as f:
        json.dump(config, f, indent=2)

    print(f"[seed-config] Seeded {config_path}")
    print(f"[seed-config]   hasCompletedOnboarding = true")
    print(f"[seed-config]   hasTrustDialogAccepted = true for {working_dir}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("working_dir", nargs="?", default=os.getcwd(), help="Working directory to trust (default: cwd)")
    parser.add_argument("--home", default=os.path.expanduser("~"), help="Home directory containing .claude.json (default: ~)")
    args = parser.parse_args()

    working_dir = os.path.abspath(args.working_dir)
    if not os.path.isdir(working_dir):
        print(f"ERROR: working dir does not exist: {working_dir}", file=sys.stderr)
        sys.exit(1)

    seed(working_dir, args.home)


if __name__ == "__main__":
    main()
