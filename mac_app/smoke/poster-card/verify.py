"""Guard the original three Mac poster-wall entry points against visual divergence."""
from pathlib import Path
import unittest

SOURCE = Path(__file__).resolve().parents[2] / "SmartDownloaderMac"

class SharedPosterContract(unittest.TestCase):
    def test_card_owns_presentation(self):
        card = (SOURCE / "MacPosterCard.swift").read_text()
        self.assertNotRegex(card, r'\bvar dark\s*=', "Card palette must not be overridden by a host page")
        self.assertRegex(card, r'static let width:\s*CGFloat\s*=\s*150')
        self.assertIn('.frame(width: Self.width)', card)
        self.assertIn('.buttonStyle(PosterHoverButtonStyle(enabled: selection == nil))', card)

    def test_all_three_entry_points_share_size_and_style(self):
        for name, start in [
            ("DramaDetailView.swift", "private func relatedCard("),
            ("MacProfileView.swift", "private func card("),
            ("MacDownloadsView.swift", "private func libraryCard("),
        ]:
            with self.subTest(page=name):
                source = (SOURCE / name).read_text()
                method = source.split(start, 1)[1].split("\n    }", 1)[0]
                self.assertEqual(method.count("MacPosterCard("), 1)
                self.assertNotRegex(method, r'dark\s*:|\.frame\(width:|\.buttonStyle\(')
                if name != "DramaDetailView.swift":
                    self.assertIn("MacPosterCard.columns", source)
                else:
                    self.assertIn("spacing: MacPosterCard.spacing", source)

if __name__ == "__main__":
    unittest.main()
