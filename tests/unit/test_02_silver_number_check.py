"""Unit tests for the silver figure number check (spec 2.7d). Run by hand, NOT part of the pipeline:

    python3 -m unittest discover -s tests/unit -v

The functions are loaded from the notebook cell that defines them (src/notebooks/02_silver_chunks.ipynb), so the
test runs the deployed code, not a copy. Pure Python: no Spark, no network, no model call.
"""
import json
import pathlib
import unittest

NOTEBOOK = pathlib.Path(__file__).resolve().parents[2] / "src" / "notebooks" / "02_silver_chunks.ipynb"


def load_number_check():
    cells = json.loads(NOTEBOOK.read_text(encoding="utf-8"))["cells"]
    source = next(s for s in ("".join(c["source"]) if isinstance(c["source"], list) else c["source"]
                              for c in cells if c["cell_type"] == "code")
                  if "def number_check" in s)
    namespace = {}
    # Safe: this runs only our own notebook function, read from the repository.
    exec(source, namespace)  # noqa: S102  # nosec B102
    return namespace


nc = load_number_check()


def counted(answer):
    """Normalised numbers the check counts in an answer (UNITS, RELATIONS, VISIBLE TEXT; unit ids removed)."""
    return [nc["normalise_number"](t) for t in nc["NUMBER"].findall(nc["checked_text"](answer)) if nc["is_counted"](t)]


class RelationIds(unittest.TestCase):
    """Every unit id in a RELATIONS line is ignored, also a list after "->" (spec 2.7d)."""

    def test_slash_list(self):
        self.assertEqual(counted("RELATIONS:\n20 -> 22/23/24/25 (breaks down into)"), [])

    def test_comma_list(self):
        self.assertEqual(counted("RELATIONS:\n6 -> 8,10,12,14"), [])

    def test_comma_and_list(self):
        self.assertEqual(counted("RELATIONS:\n6 -> 8, 10 and 12"), [])

    def test_label_numbers_still_counted(self):
        self.assertEqual(counted("RELATIONS:\n12 -> 13 (dotted line, port 443)"), ["443"])


class RealValues(unittest.TestCase):
    """Real values in a UNITS line are counted; the unit id at the start is not."""

    def test_value_and_percent(self):
        self.assertEqual(counted("UNITS:\n1. Land | 8,275 | 54%"), ["8275", "54"])

    def test_value_matches_ocr(self):
        answer = "UNITS:\n1. Land | 8,275 | 54%\nRELATIONS:\n20 -> 22/23/24/25 (breaks down into)\n6 -> 8,10,12,14"
        self.assertEqual(nc["number_check"](answer, "Land 8,275 54 %", ""), ([], []))

    def test_wrong_value_flagged(self):
        invented, missing = nc["number_check"]("UNITS:\n1. Land | 8,257 | 54%", "Land 8,275 54 %", "")
        self.assertEqual((invented, missing), (["8,257"], ["8,275"]))


if __name__ == "__main__":
    unittest.main()
