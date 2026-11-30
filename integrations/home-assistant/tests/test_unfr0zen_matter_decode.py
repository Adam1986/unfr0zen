"""Test the pure snapshot decoder without installing HA."""
import importlib
import json
from pathlib import Path
import sys
import types
import unittest

pkg = types.ModuleType("unfr0zen_matter")
pkg.__path__ = [str(Path(__file__).resolve().parents[1] / "custom_components" / "unfr0zen_matter")]
sys.modules[pkg.__name__] = pkg
decode = importlib.import_module("unfr0zen_matter.decode").decode

class DecodeTests(unittest.TestCase):
    def test_zero_false_null_and_capabilities(self):
        values, supported = decode(json.dumps({
            "opentherm_modulation": 0, "opentherm_source_on": False,
            "opentherm_water_pressure": None, "opentherm_oem_fault_code": 0,
            "supported": ["opentherm_water_pressure"]
        }))
        self.assertEqual(values["opentherm_modulation"], 0)
        self.assertIs(values["opentherm_source_on"], False)
        self.assertIsNone(values["opentherm_water_pressure"])
        self.assertIn("opentherm_water_pressure", supported)
        self.assertEqual(values["opentherm_oem_fault_code"], 0)
        self.assertNotIn("opentherm_diagnostic_code", supported)

    def test_invalid_inputs_are_not_measurements(self):
        self.assertIsNone(decode("not json"))
        self.assertIsNone(decode("[]"))
        values, _ = decode('{"opentherm_modulation":true,"opentherm_water_pressure":NaN,"opentherm_fault":0,"opentherm_oem_fault_code":-1}')
        for key in ("opentherm_modulation","opentherm_water_pressure","opentherm_fault","opentherm_oem_fault_code"):
            self.assertIsNone(values[key])
