"""End-to-end demo forecasts from the committed empirical dataset."""
import math

from fastapi import FastAPI
from fastapi.testclient import TestClient
import numpy as np
import pandas as pd
import pytest

from govisense.api.routes import farmer
from govisense.config import settings
from govisense.models.advisor_forecasts import advisor_projection
from govisense.models.a2_price_forecast import PriceForecaster
from govisense.models.harvest_volume import HarvestVolumeForecaster


def _history(months=24):
    dates = pd.date_range("2020-01-01", periods=months, freq="MS")
    return pd.DataFrame({
        "date": dates,
        "year_month": dates.strftime("%Y-%m"),
        "crop": "big_onion",
        "source": "real",
        "month": dates.month,
        "wholesale_price_rs_kg": 100 + np.arange(months, dtype=float),
        "retail_price_rs_kg": 125 + np.arange(months, dtype=float),
        "harvest_volume_mt": 1000 + np.arange(months, dtype=float),
        "planted_extent_ha": 100.0,
        "yield_mt_per_ha": 15.0,
        "rainfall_anomaly_mm": 0.0,
        "temp_anomaly_celsius": 0.0,
        "import_volume_mt": 0.0,
        "actual_spi": 0.0,
    })


def test_demo_farmer_api_uses_real_models_for_march_2027(monkeypatch):
    monkeypatch.setattr(settings, "allow_stale_forecasts", True)
    monkeypatch.setattr(HarvestVolumeForecaster, "_N_ESTIMATORS", 3)
    monkeypatch.setattr(PriceForecaster, "_N_ESTIMATORS", 3)
    monkeypatch.setitem(HarvestVolumeForecaster._LGB_PARAMS_BASE, "num_threads", 1)
    monkeypatch.setitem(PriceForecaster._LGB_PARAMS, "num_threads", 1)
    monkeypatch.setattr(farmer.report_store, "get_total_reported_area", lambda *a, **k: 0.0)
    advisor_projection.cache_clear()

    app = FastAPI()
    app.include_router(farmer.router)
    app.dependency_overrides[farmer.require_farmer] = lambda: {"pseudonymous_id": "demo-test"}
    app.dependency_overrides[farmer.get_optional_current_user] = lambda: None
    app.dependency_overrides[farmer.get_db] = lambda: None

    params = {
        "district": "Anuradhapura",
        "land_ha": 1.5,
        "planting_month": 12,
        "water_source": "canal_tank",
        "water_reliability": "reliable",
        "conditions_confirmed": "true",
        "soil_ph": 6.5,
        "annual_rainfall_mm": 1100,
        "avg_temp_c": 28,
        "zone": "dry",
        "as_of": "2026-12-12",
    }
    try:
        with TestClient(app) as client:
            response = client.get("/api/farmer/top3", params=params)
        assert response.status_code == 200, response.text
        payload = response.json()
        assert payload["demonstration_mode"] is True
        assert payload["model_cutoff"] == "2024-12-01"
        crops = {item["crop_id"]: item for item in payload["top3"]}
        for crop_id in ("big_onion", "chilli_green"):
            item = crops[crop_id]
            assert item["harvest_period"].startswith("2027-03")
            assert item["forecast_label"] == "Demonstration projection"
            assert math.isfinite(item["supply_forecast_mt"])
            assert math.isfinite(item["spi_ratio_at_harvest"])
            assert item["spi_band_at_harvest"] in {"Glut", "Balanced", "Shortage"}
            assert math.isfinite(item["price_forecast"]["p50_rs_kg"])
            assert math.isfinite(item["price_forecast"]["retail_p50_rs_kg"])
            assert math.isfinite(item["expected_net_profit_per_acre"]["p10_rs_per_acre"])
            assert len(item["monthly_price_ranges_12m"]) == 12
            assert item["monthly_price_ranges_12m"][0]["target_month"] == "2026-12"
            assert item["monthly_price_ranges_12m"][-1]["target_month"] == "2027-11"
            assert all(point["forecast_label"] == "Demonstration projection"
                       for point in item["monthly_price_ranges_12m"])
    finally:
        advisor_projection.cache_clear()


def test_production_forecast_horizon_stays_at_24_months(monkeypatch):
    from govisense.models.forecast_origin import forecast_from_origin
    monkeypatch.setattr(settings, "allow_stale_forecasts", False)
    with pytest.raises(ValueError, match="1..24 months"):
        forecast_from_origin(_history(), object(), object(), 25)


def test_demo_forecast_horizon_extends_to_60_months(monkeypatch):
    from types import SimpleNamespace
    from govisense.models.forecast_origin import forecast_from_origin

    class Supply:
        def predict_row(self, row):
            return SimpleNamespace(point_forecast=100.0)

    class Price:
        def forecast_step(self, row, horizon):
            return SimpleNamespace(best_forecast=50.0)

    monkeypatch.setattr(settings, "allow_stale_forecasts", True)
    assert len(forecast_from_origin(_history(), Supply(), Price(), 60)) == 60
    with pytest.raises(ValueError, match="1..60 months"):
        forecast_from_origin(_history(), Supply(), Price(), 61)


def test_officer_forecast_and_price_outlook_return_demo_projections(monkeypatch):
    from govisense.api import main

    monkeypatch.setattr(settings, "allow_stale_forecasts", True)
    monkeypatch.setattr(HarvestVolumeForecaster, "_N_ESTIMATORS", 3)
    monkeypatch.setattr(PriceForecaster, "_N_ESTIMATORS", 3)
    monkeypatch.setitem(HarvestVolumeForecaster._LGB_PARAMS_BASE, "num_threads", 1)
    monkeypatch.setitem(PriceForecaster._LGB_PARAMS, "num_threads", 1)
    main.load_and_train(init_database=False)
    latest = main.get_latest_forecasts("big_onion")["big_onion"]
    assert latest["observation_cutoff"] == "2024-12"
    assert latest["forecast_label"] == "Demonstration projection"
    assert len(latest["monthly_projection"]) == 12
    assert latest["monthly_projection"][2]["period"] == "2025-03"
    prices = main.get_price_outlook("big_onion")["crops"]["big_onion"]
    assert prices["observation_cutoff"] == "2024-12"
    assert prices["retail_price"]["p50"] > prices["farmgate_price"]["p50"]
