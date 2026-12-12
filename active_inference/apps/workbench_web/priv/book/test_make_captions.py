import unittest

import make_captions as mc


class VttTests(unittest.TestCase):
    def test_time_format(self):
        self.assertEqual(mc.vtt_time(3725.5), "01:02:05.500")

    def test_document(self):
        doc = mc.to_vtt([(0, 1.25, " Hello  world "), (1.25, 1.25, "empty span"), (2, 3, "")])
        self.assertEqual(doc, "WEBVTT\n\n00:00:00.000 --> 00:00:01.250\nHello world\n")


if __name__ == "__main__":
    unittest.main()
