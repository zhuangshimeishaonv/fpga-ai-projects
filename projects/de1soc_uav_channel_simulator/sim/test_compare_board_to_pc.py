#!/usr/bin/env python3
"""Unit tests for the board/PC public H/D representation."""

from __future__ import annotations

import importlib.util
from pathlib import Path
import unittest

import numpy as np


ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location(
    "compare_board_to_pc", ROOT / "scripts/compare_board_to_pc.py")
MODULE = importlib.util.module_from_spec(SPEC)
assert SPEC.loader is not None
SPEC.loader.exec_module(MODULE)


class CompactReferencePairsTest(unittest.TestCase):
    def test_compacts_h_and_d_together_and_zero_fills(self) -> None:
        h = np.zeros((MODULE.SNAPSHOTS, MODULE.PATHS), dtype=np.complex128)
        d = np.zeros((MODULE.SNAPSHOTS, MODULE.PATHS), dtype=np.float64)

        h[0, 0], d[0, 0] = 0.25 + 0.5j, 1.25e-6
        h[0, 1], d[0, 1] = 0.0 + 0.0j, 2.0e-6  # invalid H hole
        h[0, 2], d[0, 2] = -0.5 + 0.125j, 3.5e-6
        h[0, 3], d[0, 3] = 0.75 - 0.25j, 20.0e-6  # delay >= 1024
        h[0, 4], d[0, 4] = complex(np.nan, 0.0), 4.0e-6

        compact_h, compact_d, packed = MODULE.compact_reference_pairs(h, d)

        self.assertEqual(compact_h[0, 0], h[0, 0])
        self.assertEqual(compact_d[0, 0], d[0, 0])
        self.assertEqual(compact_h[0, 1], h[0, 2])
        self.assertEqual(compact_d[0, 1], d[0, 2])
        self.assertTrue(np.all(compact_h[0, 2:] == 0))
        self.assertTrue(np.all(compact_d[0, 2:] == 0))
        self.assertEqual(
            len(packed), MODULE.SNAPSHOTS * MODULE.PATHS * 3 * 4)

    def test_preserves_row_boundaries(self) -> None:
        h = np.zeros((MODULE.SNAPSHOTS, MODULE.PATHS), dtype=np.complex128)
        d = np.zeros((MODULE.SNAPSHOTS, MODULE.PATHS), dtype=np.float64)
        h[0, 79], d[0, 79] = 0.1 + 0.2j, 1.0e-6
        h[1, 7], d[1, 7] = 0.3 + 0.4j, 2.0e-6

        compact_h, compact_d, _ = MODULE.compact_reference_pairs(h, d)

        self.assertEqual(compact_h[0, 0], h[0, 79])
        self.assertEqual(compact_h[1, 0], h[1, 7])
        self.assertEqual(compact_d[0, 0], d[0, 79])
        self.assertEqual(compact_d[1, 0], d[1, 7])


if __name__ == "__main__":
    unittest.main()
