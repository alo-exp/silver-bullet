import unittest
import _bootstrap  # noqa: F401
from sr import schema

S = {
    "type": "object",
    "required": ["id", "level"],
    "properties": {
        "id": {"type": "string", "minLength": 1, "pattern": r"^[A-Z]\d+$"},
        "level": {"enum": ["native", "none"]},
        "n": {"type": "integer", "minimum": 0},
        "tags": {"type": "array", "items": {"type": "string"}, "minItems": 1},
        "quote": {"type": ["string", "null"]},
    },
}


class Validate(unittest.TestCase):
    def test_valid_object_has_no_errors(self):
        self.assertEqual(schema.validate({"id": "A1", "level": "none", "n": 2, "tags": ["x"], "quote": None}, S), [])

    def test_missing_required_is_reported_with_path(self):
        errs = schema.validate({"id": "A1"}, S)
        self.assertEqual(errs, ["$.level: required"])

    def test_wrong_type_enum_pattern_minimum_items(self):
        errs = schema.validate({"id": "a1", "level": "yes", "n": -1, "tags": []}, S)
        self.assertEqual(sorted(errs), sorted([
            "$.id: 'a1' does not match ^[A-Z]\\d+$", "$.level: 'yes' not in ['native', 'none']",
            "$.n: -1 below minimum 0", "$.tags: fewer than 1 items"]))

    def test_nested_path_and_bool_is_not_integer(self):
        errs = schema.validate({"id": "A1", "level": "none", "n": True, "tags": [1]}, S)
        self.assertEqual(sorted(errs), ["$.n: True is not integer", "$.tags[0]: 1 is not string"])


if __name__ == "__main__":
    unittest.main()
