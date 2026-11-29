import tempfile
import unittest
from pathlib import Path

from coupling_guard import collect, diff_growth


class CouplingGuardTests(unittest.TestCase):
    def test_replacing_an_old_edge_does_not_hide_a_new_direction(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            goals = self.write_view(root, "Goals", "GoalsScreen", "struct GoalsScreen { let summary: HabitsSummary }")
            self.write_view(root, "Habits", "HabitsSummary", "struct HabitsSummary {}")
            self.write_view(root, "Health", "HealthSummary", "struct HealthSummary {}")
            baseline, _, files = collect(root, min_expected_files=3)
            self.assertEqual(files, 3)
            self.assertEqual(baseline["C"], {"Views/Goals→Views/Habits": 1})

            # 来源的引用总数仍是 1，但依赖目标发生了变化。
            goals.write_text("struct GoalsScreen { let summary: HealthSummary }", encoding="utf-8")
            changed, _, _ = collect(root, min_expected_files=3)
            self.assertEqual(sum(changed["C"].values()), sum(baseline["C"].values()))
            self.assertEqual(diff_growth(changed, baseline), [("C", "Views/Goals→Views/Health", 1, 0)])

            goals.write_text("struct GoalsScreen {}", encoding="utf-8")
            reduced, _, _ = collect(root, min_expected_files=3)
            self.assertEqual(diff_growth(reduced, baseline), [])

    @staticmethod
    def write_view(root, feature, name, source):
        path = root / "Views" / feature / (name + ".swift")
        path.parent.mkdir(parents=True)
        path.write_text(source, encoding="utf-8")
        return path


if __name__ == "__main__":
    unittest.main()
