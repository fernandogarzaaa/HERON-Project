import unittest

from stats import mean, median


class Stats(unittest.TestCase):
    def test_mean(self):
        self.assertEqual(mean([1, 2, 6]), 3)

    def test_median_of_an_even_count(self):
        self.assertEqual(median([1, 3, 5, 9]), 4)

    def test_median_of_unsorted_values(self):
        self.assertEqual(median([9, 1, 5]), 5)


if __name__ == "__main__":
    unittest.main()
