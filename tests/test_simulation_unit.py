"""Simulation regression checks without a database or model-training startup.

Run with: python -m unittest discover -s tests -p test_simulation_unit.py
"""
import unittest
from datetime import datetime
from unittest.mock import patch

from fastapi import FastAPI
from fastapi.testclient import TestClient

from govisense.api.routes import officer
from govisense.api.schemas import SimulationRequest


class SimulationTests(unittest.TestCase):
    def setUp(self):
        app = FastAPI()
        app.include_router(officer.router)
        app.dependency_overrides[officer.require_officer] = lambda: {"role": "officer"}
        self.client = TestClient(app)

    def simulate(self, **changes):
        payload = dict(crop="big_onion", month=8, custom_planted_extent_ha=1000,
                       custom_yield_mt_ha=15, custom_loss_pct=0.15)
        payload.update(changes)
        response = self.client.post("/api/simulate", json=payload)
        self.assertEqual(response.status_code, 200, response.text)
        return response.json()

    def test_loss_is_applied_once_and_chart_supply_matches_gap(self):
        result = self.simulate()
        self.assertEqual(result["gross_harvest_mt"], 15000)
        self.assertEqual(result["simulated_supply_mt"], 12750)
        self.assertEqual(result["effective_supply_mt"], 12750)
        self.assertEqual(result["projected_demand_mt"], 11606.2)
        self.assertEqual(result["simulated_gap_mt"], 1143.8)
        for scenario in result["scenarios"].values():
            self.assertAlmostEqual(scenario["supply_mt"] - scenario["demand_mt"], scenario["gap_mt"])

    def test_month_changes_demand_without_changing_harvest(self):
        august = self.simulate()
        december = self.simulate(month=12)
        self.assertEqual(december["month"], 12)
        self.assertEqual(december["projected_demand_mt"], 14223.3)
        self.assertEqual(december["simulated_gap_mt"], -1473.3)
        self.assertEqual(august["effective_supply_mt"], december["effective_supply_mt"])

    def test_import_contribution_and_extreme_losses(self):
        for loss, domestic in [(0, 15000), (0.15, 12750), (1, 0)]:
            with self.subTest(loss=loss):
                result = self.simulate(custom_loss_pct=loss, custom_import_volume_mt=1000)
                self.assertEqual(result["simulated_supply_mt"], domestic)
                self.assertEqual(result["effective_supply_mt"], domestic + 400)

    def test_zero_area_is_preserved(self):
        result = self.simulate(custom_planted_extent_ha=0)
        self.assertEqual(result["effective_supply_mt"], 0)
        self.assertEqual(result["simulated_gap_mt"], -11606.2)

    def test_invalid_month_and_agronomic_inputs_return_422(self):
        for field, values in {"month": [0, 13, 1.5, True],
                              "custom_loss_pct": [-0.1, 1.1],
                              "custom_planted_extent_ha": [-1],
                              "custom_yield_mt_ha": [-1],
                              "custom_import_volume_mt": [-1]}.items():
            for value in values:
                with self.subTest(field=field, value=value):
                    response = self.client.post("/api/simulate", json={"crop": "big_onion", field: value})
                    self.assertEqual(response.status_code, 422)

    def test_omitted_month_uses_sri_lanka_calendar(self):
        with patch.object(officer, "datetime") as clock:
            clock.now.return_value = datetime(2026, 12, 1)
            result = officer.simulate_scenario(SimulationRequest(crop="big_onion"))
            self.assertEqual(result["month"], 12)
            self.assertEqual(clock.now.call_args.args[0].utcoffset(None).total_seconds(), 19800)


if __name__ == "__main__":
    unittest.main()
