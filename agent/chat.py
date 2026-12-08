#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Launcher for the Open IP chat agent (Claude API). Needs `pip install anthropic`."""

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from open_ip_agent.chat import main  # noqa: E402

if __name__ == "__main__":
    main()
