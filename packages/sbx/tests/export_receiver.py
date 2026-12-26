# Copyright (c) 2026 Bad3r
"""Run the export receiver in a separate process as the fixture owner."""

import sys

from sbx.export import main

if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
