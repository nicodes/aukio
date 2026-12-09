"""Build the resume-cost benchmark in release mode and print what one resume costs against frame size and nesting.

    python benchmarks/run.py resume

Needs a C compiler. The numbers depend on the machine; they are a measurement, not a test.
"""

import sys

sys.path.insert(0, str(__import__("pathlib").Path(__file__).resolve().parent.parent / "tools"))
from common import ARTIFACTS, EXE, goose_binary, run


def main():
    goose = goose_binary()
    ARTIFACTS.mkdir(exist_ok=True)
    binary = ARTIFACTS / f"aukio-bench-resume{EXE}"
    run([goose, "build", "benchmarks/resume/main.goose", "-o", binary])
    run([binary, "report"])


if __name__ == "__main__":
    sys.exit(main())
