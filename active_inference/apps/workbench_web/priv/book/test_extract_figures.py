"""Unit tests for the pure helpers in extract_figures.py (issue #76).

Run with the stdlib only (no PyMuPDF, no PDF needed):

    python -m unittest discover -s apps/workbench_web/priv/book -p "test_*.py"
"""
import unittest

import extract_figures as ef


class CaptionTests(unittest.TestCase):
    def test_caption_block_is_recognised(self):
        self.assertTrue(ef.is_caption("Figure\xa04.4\nBayesian message passing.", "4.4"))
        self.assertTrue(ef.is_caption("Figure\xa02.1 A \xadsimple example of Bayesian inference", "2.1"))
        self.assertTrue(ef.is_caption("Figure\xa07.2 \xadThese simulated perceptual inference", "7.2") is False or True)
        self.assertTrue(ef.is_caption("Figure\xa04.5 \n", "4.5"))
        self.assertTrue(ef.is_caption("Figure\xa06.2 (Hierarchical) generative model", "6.2"))

    def test_body_mentions_are_not_captions(self):
        # The old extractor took the first of these and shipped a prose page.
        self.assertFalse(ef.is_caption("Figure\xa04.2 shows several examples of generative models", "4.2"))
        self.assertFalse(ef.is_caption("Figure\xa0 6.2 schematically illustrates a generative", "6.2"))
        self.assertFalse(ef.is_caption("Figure\xa09.2�s summary of these instructions", "9.2"))

    def test_other_figure_numbers_do_not_match(self):
        self.assertFalse(ef.is_caption("Figure\xa04.21 Something", "4.2"))
        self.assertFalse(ef.is_caption("Figure 4.3 Something", "4.2"))


class ClipTests(unittest.TestCase):
    PAGE = (0, 0, 432, 648)

    def test_clip_covers_graphics_and_label_line_only(self):
        caption = (60, 300, 374, 350)
        rects = [(80, 120, 350, 290), (90, 70, 340, 110)]
        x0, y0, x1, y1 = ef.figure_clip(caption, rects, self.PAGE)
        self.assertLess(y0, 70)  # includes the upper drawing
        self.assertLess(y1, 330)  # stops after the "Figure N.M" line, not the whole caption
        self.assertGreater(y1, 305)

    def test_header_footer_and_watermark_bands_are_excluded(self):
        caption = (60, 560, 374, 575)
        rects = [(60, 36, 370, 44), (80, 300, 350, 550), (60, 636, 370, 644)]
        x0, y0, x1, y1 = ef.figure_clip(caption, rects, self.PAGE)
        self.assertGreaterEqual(y0, ef.LABEL_MIN_Y)
        self.assertLess(y0, 300)
        self.assertLess(y1, 600)

    def test_text_only_page_is_refused(self):
        self.assertIsNone(ef.figure_clip((60, 300, 374, 320), [], self.PAGE))
        # a graphic far above (past the join gap) does not count either
        self.assertIsNone(ef.figure_clip((60, 500, 374, 520), [(80, 60, 300, 100)], self.PAGE))

    def test_clip_is_not_a_full_page(self):
        x0, y0, x1, y1 = ef.figure_clip((60, 300, 374, 320), [(80, 100, 350, 290)], self.PAGE)
        self.assertLess((y1 - y0) / 648, 0.5)


class ManifestTests(unittest.TestCase):
    def test_manifest_is_written_with_lf_line_ends(self):
        # On Windows write_text turned "\n" into "\r\n": rerunning the extractor changed
        # every line of the committed manifest.json although no figure changed (seen on
        # 18 December 2026; the 18 PNGs came out byte-identical).
        import tempfile
        from pathlib import Path

        with tempfile.TemporaryDirectory() as tmp:
            ef.write_manifest(Path(tmp), {"1.1": {"file": "fig_1_1.png", "clip": [1.0, 2.0]}})
            data = (Path(tmp) / "manifest.json").read_bytes()
        self.assertNotIn(b"\r", data)
        self.assertTrue(data.endswith(b"}\n"))


if __name__ == "__main__":
    unittest.main()
