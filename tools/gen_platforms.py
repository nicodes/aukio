"""Write the git-ignored platform/aukio.goose next to every program in this repository that imports it.

    python tools/gen_platforms.py <linux|macos|windows>

Mise's setup task passes `{{os()}}`. A Goose program cannot learn its operating system without binding a platform
library, so the operating system is named outside Goose and tools/gen_platform.goose writes the one import.
"""

import sys

from common import PLATFORM_PROGRAMS, goose_binary, run


def main(argv):
    if len(argv) != 2:
        raise SystemExit(__doc__)
    goose = goose_binary()
    for program in PLATFORM_PROGRAMS:
        run([goose, "run", "tools/gen_platform.goose", "--", program, argv[1]])
    print(f"Wrote platform/aukio.goose for {len(PLATFORM_PROGRAMS)} programs ({argv[1]})")


if __name__ == "__main__":
    main(sys.argv)
