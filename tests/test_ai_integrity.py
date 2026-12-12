"""Regression checks for causal forecasts and honest farmer recommendations."""
from datetime import date
from types import SimpleNamespace

import numpy as np
import pandas as pd
import pytest

from govisense.data.clean import engineer_features
from govisense.models.forecast_origin import forecast_from_origin
from govisense.models.target_area import TargetAreaCalculator


@pytest.fixture(autouse=True, scope="module")
def isolate_test_database():
    """These tests use no database; route dependencies are replaced explicitly."""
    yield


def history(months=60):
    dates = pd.date_range("2020-01-01", periods=months, freq="MS")
    return pd.DataFrame({"date": dates, "year_month": dates.strftime("%Y-%m"),
        "crop": "big_onion", "source": "real", "month": dates.month,
        "wholesale_price_rs_kg": 100 + np.arange(months, dtype=float),
        "retail_price_rs_kg": 125 + np.arange(months, dtype=float),
        "harvest_volume_mt": 1000 + np.arange(months, dtype=float),
        "planted_extent_ha": 100.0, "yield_mt_per_ha": 15.0,
        "rainfall_anomaly_mm": 0.0, "temp_anomaly_celsius": 0.0,
        "import_volume_mt": 0.0, "actual_spi": 0.0})


def test_future_features_are_recursive_and_calendar_aligned():
    rows = []
    class Supply:
        def predict_row(self, row):
            rows.append(row)
            return SimpleNamespace(point_forecast=float(row.harvest_volume_lag1) + 10)
    class Price:
        def forecast_step(self, row, horizon):
            return SimpleNamespace(best_forecast=float(row.wholesale_price_lag1) + 1)
    data = history(24)
    steps = forecast_from_origin(data, Supply(), Price(), 3)
    assert [s.row.year_month for s in steps] == ["2022-01", "2022-02", "2022-03"]
    assert rows[0].wholesale_price_lag1 == data.iloc[-1].wholesale_price_rs_kg
    assert rows[1].wholesale_price_lag1 == steps[0].price.best_forecast
    assert rows[1].harvest_volume_lag1 == steps[0].supply.point_forecast
    assert pd.isna(rows[0].wholesale_price_rs_kg)
    assert data.iloc[-1].year_month == "2021-12"


def test_missing_months_are_not_treated_as_contiguous():
    with pytest.raises(ValueError, match="contiguous"):
        forecast_from_origin(history(24).drop(index=10), None, None, 1)


def test_price_calibration_is_never_refitted_and_no_fixed_horizon_drift(monkeypatch):
    from govisense.models import a2_price_forecast as module
    fitted_sizes = []
    original = module.lgb.train
    def train(params, dataset, **kwargs):
        fitted_sizes.append(len(dataset.label))
        return original({**params, "num_threads": 1}, dataset, **kwargs)
    monkeypatch.setattr(module.lgb, "train", train)
    model = module.PriceForecaster("big_onion")
    model._N_ESTIMATORS = 2
    data = engineer_features(history())
    model.train_and_select(data.iloc[:-6], data.iloc[-6:])
    assert len(fitted_sizes) == 3
    assert fitted_sizes == [42, 42, 42]  # 54 fit months less 12 lag warmup months
    model.served_model = "lightgbm"
    row = data.iloc[-1]
    assert model.forecast_step(row, 1).best_forecast == model.forecast_step(row, 12).best_forecast
    with pytest.raises(ValueError, match="chronologically"):
        model.train_and_select(data, data.tail(6))


@pytest.fixture
def advisor(monkeypatch):
    from govisense.api.routes import farmer
    monkeypatch.setattr(farmer.report_store, "get_total_reported_area", lambda *args, **kwargs: 0.0)
    monkeypatch.setattr(farmer, "advisor_projection", lambda *args: {"steps": [], "reason": "unsupported_crop"})
    monkeypatch.setattr(farmer, "compute_data_version", lambda: "test")
    monkeypatch.setattr(farmer, "compute_model_version", lambda: "test")
    monkeypatch.setattr(farmer, "get_git_commit", lambda: "test")
    monkeypatch.setattr(farmer, "compute_dataset_provenance", lambda: {"data_quality": "estimated", "is_demo": False, "db_fallback": False})
    return farmer


def test_recommendations_respect_total_land_and_missing_evidence(advisor):
    result = advisor.farmer_top3_recommendations(as_of=date(2026, 11, 10), land_ha=1.0,
        district="Anuradhapura", planting_month=11, water_source="canal_tank",
        water_reliability="reliable", conditions_confirmed=True, soil_ph=6.5)
    assert result["top3"]
    assert sum(c["allocated_ha"] for c in result["top3"]) <= 1.0
    assert result["season"] == "Maha 2026/2027"
    for crop in result["top3"]:
        assert crop["confidence_badge"] == "low"
        assert crop["price_forecast"] is None
        assert crop["spi_ratio_at_harvest"] is None
        assert crop["status"] != "APPROVED"
        assert crop["allocated_ha"] <= 0.6
        req = advisor.get_crop_requirements()[crop["crop_id"]]
        harvest_month = (11 - 1 + req.duration_months) % 12 + 1
        demand = advisor.demand_estimator.estimate(crop["crop_id"], harvest_month).demand_mt
        expected = TargetAreaCalculator().compute(crop["crop_id"], result["season"], demand * 4,
            req.yield_mid_mt_ha, req.loss_pct)
        assert crop["target_area_ha"] == expected.a_target_ha


def test_target_full_crop_does_not_displace_eligible_candidates(advisor, monkeypatch):
    monkeypatch.setattr(advisor.report_store, "get_total_reported_area",
        lambda crop, *args, **kwargs: 1e9 if crop == "brinjal" else 0.0)
    result = advisor.farmer_top3_recommendations(as_of=date(2026, 11, 10), land_ha=1.0,
        district="Anuradhapura", planting_month=11, water_source="canal_tank",
        water_reliability="reliable", conditions_confirmed=True, soil_ph=6.5)
    assert result["top3"]
    assert all(c["crop_id"] != "brinjal" for c in result["top3"])


def test_no_details_returns_catalog_not_personalised_recommendations(advisor, monkeypatch):
    def must_not_rank(*args):
        pytest.fail("An incomplete profile must never enter farm scoring")
    monkeypatch.setattr(advisor.suitability_scorer, "rank_crops", must_not_rank)
    result = advisor.farmer_top3_recommendations()
    assert result["recommendation_level"] == "general"
    assert result["setup_required"] is True
    assert result["top3"] == []
    assert result["general_suggestions"]
    assert set(result["missing_inputs"]) == {"district", "land_ha", "planting_month",
        "water_source", "water_reliability", "conditions_confirmed"}


def test_legacy_defaults_do_not_bypass_confirmation(advisor):
    result = advisor.farmer_top3_recommendations(district="Anuradhapura", land_ha=1,
        soil_ph=6.5, is_rainfed=False, current_month=11)
    assert result["setup_required"]
    assert not result["top3"]


def test_unknown_soil_and_weather_are_excluded(advisor):
    result = advisor.farmer_top3_recommendations(district="Matale", land_ha=1,
        planting_month=11, water_source="rainfall", water_reliability="uncertain",
        conditions_confirmed=True)
    assert result["recommendation_level"] == "preliminary"
    assert "Soil suitability not verified" in result["message"]
    assert {"soil_ph", "annual_rainfall_mm", "avg_temp_c", "zone"} <= set(result["missing_inputs"])
    assert result["top3"]
    for crop in result["top3"]:
        assert crop["assumed_inputs"] == []
        assert crop["confidence_badge"] == "low"
        assert crop["fit_score"] == 0
        assert crop["allocated_ha"] == 0
        assert not any("pH=6.5" in r or "temp=28" in r for r in crop["suitability_reasons"])


def test_supplied_conditions_enable_personalisation(advisor):
    result = advisor.farmer_top3_recommendations(district="Matale", land_ha=1,
        planting_month=11, water_source="well", water_reliability="reliable",
        conditions_confirmed=True, soil_ph=6.8, annual_rainfall_mm=900,
        water_mm_available=500, avg_temp_c=26, zone="intermediate")
    assert result["recommendation_level"] == "personalised"
    assert result["missing_inputs"] == []
    assert result["input_sources"]["soil_ph"] == "supplied_measurement"


def test_http_cannot_bypass_setup_and_rejects_invalid_measurements(advisor):
    from fastapi import FastAPI
    from fastapi.testclient import TestClient
    app = FastAPI()
    app.include_router(advisor.router)
    app.dependency_overrides[advisor.require_farmer] = lambda: {"pseudonymous_id": "test"}
    app.dependency_overrides[advisor.get_optional_current_user] = lambda: None
    app.dependency_overrides[advisor.get_db] = lambda: None
    with TestClient(app) as client:
        response = client.get("/api/farmer/top3", params={"soil_ph": 6.5, "is_rainfed": False})
        assert response.status_code == 200
        assert response.json()["setup_required"]
        assert not response.json()["top3"]
        assert client.get("/api/farmer/top3", params={"soil_ph": 15}).status_code == 422
        assert client.get("/api/farmer/top3", params={"land_ha": 0}).status_code == 422
        assert client.get("/api/farmer/top3", params={"planting_month": 13}).status_code == 422


def test_profile_update_preserves_unknown_ph_and_confirmation(advisor, monkeypatch):
    existing = SimpleNamespace()
    existing.to_dict = lambda: {"soil_ph": existing.soil_ph, **existing.farm_conditions}
    class Query:
        def __init__(self, result):
            self.result = result
        def filter(self, *args):
            return self
        def first(self):
            return self.result
    class Database:
        committed = False
        def query(self, model):
            return Query(SimpleNamespace(district_id=2) if model is advisor.DistrictModel else existing)
        def commit(self):
            self.committed = True
    db = Database()
    monkeypatch.setattr(advisor, "resolve_division_id", lambda *args: None)
    payload = advisor.FarmerProfileCreateOrUpdate(pseudonymous_id="test", district="Matale",
        total_land_ha=1, irrigation_type="irrigated", soil_ph=None,
        water_source="well", water_reliability="limited", planting_month=11,
        conditions_confirmed=True)
    result = advisor.upsert_farmer_profile(payload, db=db, current_user={})
    assert db.committed
    assert result["profile"]["soil_ph"] is None
    assert result["profile"]["conditions_confirmed"] is True
    assert result["profile"]["water_reliability"] == "limited"
    assert existing.irrigation_code == "agro_well"


def test_profile_cannot_confirm_incomplete_setup(advisor):
    from fastapi import HTTPException
    payload = advisor.FarmerProfileCreateOrUpdate(pseudonymous_id="test", district="Matale",
        total_land_ha=1, irrigation_type="rainfed", conditions_confirmed=True)
    with pytest.raises(HTTPException) as error:
        advisor.upsert_farmer_profile(payload, db=None, current_user={})
    assert error.value.status_code == 422


def test_entered_farm_details_are_passed_to_the_scorer(advisor, monkeypatch):
    inputs = []
    monkeypatch.setattr(advisor.suitability_scorer, "rank_crops", lambda conditions: inputs.append(conditions) or [])
    advisor.farmer_top3_recommendations(district="Matale", land_ha=2.5,
        planting_month=3, water_source="rainfall", water_reliability="limited",
        conditions_confirmed=True, soil_ph=5.4)
    assert inputs[0]["soil_ph"] == 5.4
    assert inputs[0]["is_rainfed"] is True
    assert inputs[0]["district"] == "Matale"
    assert inputs[0]["current_month"] == 3
    assert inputs[0]["total_land_ha"] == 2.5


def test_historical_projection_discards_later_data_and_stale_inputs(monkeypatch):
    from govisense.models import advisor_forecasts as module
    module.advisor_projection.cache_clear()
    monkeypatch.setattr(module, "load_monthly_dataset", lambda: history(60))
    result = module.advisor_projection("big_onion", "2026-11-01", "test")
    assert result["reason"] == "stale_observations"
    assert result["steps"] == []
    assert result["cutoff"] == "2024-12-01"


def test_historical_training_and_recursive_projection_end_to_end(monkeypatch):
    from govisense.models import advisor_forecasts as module
    module.advisor_projection.cache_clear()
    monkeypatch.setattr(module, "load_monthly_dataset", lambda: history(72))
    monkeypatch.setattr(module.HarvestVolumeForecaster, "_N_ESTIMATORS", 2)
    monkeypatch.setattr(module.PriceForecaster, "_N_ESTIMATORS", 2)
    monkeypatch.setitem(module.HarvestVolumeForecaster._LGB_PARAMS_BASE, "num_threads", 1)
    monkeypatch.setitem(module.PriceForecaster._LGB_PARAMS, "num_threads", 1)
    result = module.advisor_projection("big_onion", "2024-12-15", "historical-test")
    assert result["cutoff"] == "2024-11-01"
    assert len(result["steps"]) == 12
    assert result["steps"][0].row.year_month == "2024-12"
    assert result["steps"][-1].row.year_month == "2025-11"
    assert all(np.isfinite(step.price.best_forecast) for step in result["steps"])


def test_spi_scenarios_use_configured_import_share(monkeypatch):
    from govisense.models.a3_supply_pressure import SupplyPressureEngine, settings
    monkeypatch.setattr(settings, "import_absorption_factor", 0.7)
    engine = SupplyPressureEngine()
    result = engine.compute_spi("big_onion", 100, 4, import_volume_mt=100,
        supply_low_mt=100, supply_high_mt=100)
    assert result.scenarios["low"].spi_ratio == pytest.approx(result.spi_ratio_raw, abs=0.001)
    assert result.scenarios["high"].spi_ratio == pytest.approx(result.spi_ratio_raw, abs=0.001)


def test_feedback_recalculation_never_writes_a_fake_forecast(monkeypatch):
    from govisense.api.routes import feedback
    class Session:
        def commit(self):
            pass
        def add(self, value):
            pytest.fail("Recalculation must not create a forecast snapshot")
    monkeypatch.setattr(feedback, "Session", Session)
    monkeypatch.setattr(feedback, "ensure_crop_exists", lambda *args: "big_onion")
    monkeypatch.setattr(feedback, "resolve_district_id", lambda *args: 1)
    monkeypatch.setattr(feedback, "ensure_pipeline_run", lambda *args, **kwargs: None)
    monkeypatch.setattr(feedback.report_store, "get_total_reported_area", lambda *args, **kwargs: 10)
    response = feedback.retrigger_pipeline(feedback.ReTriggerPayload(
        crop_id="big_onion", season="Yala 2026", target_month=5), db=Session())
    assert response["retrained"] is False
    assert response["recalculated"] is True
    assert response["forecast_snapshot_created"] is False
    assert response["refit_inputs"]["refit_price_p50"] is None
    assert response["data_quality"] == "estimated"


def test_report_totals_respect_crop_alias_and_as_of(monkeypatch, tmp_path):
    from govisense.feedback.planting_reports import PlantingReportStore, PlantingReport
    store = PlantingReportStore(storage_path=tmp_path / "reports.json", sync_db=False)
    reports = [PlantingReport("chilli", "Yala 2026", 1, 1, True, "test",
        timestamp="2026-04-01T00:00:00+00:00"),
        PlantingReport("chilli", "Yala 2026", 2, 2, True, "test2",
        timestamp="2026-06-01T00:00:00+00:00")]
    store._reports = reports
    monkeypatch.setattr(store, "_ensure_loaded", lambda: None)
    assert store.get_total_reported_area("chilli_green", "Yala 2026", as_of=date(2026, 5, 1)) == 1


def test_backtest_calibration_precedes_outer_test(monkeypatch):
    from govisense.evaluation import backtest
    from govisense.models.harvest_volume import HarvestVolumeForecaster
    from govisense.models.a2_price_forecast import PriceForecaster
    data = engineer_features(history(60))
    outer_train, outer_test = data.iloc[:54], data.iloc[54:]
    monkeypatch.setattr(backtest, "get_walk_forward_splits", lambda *args, **kwargs:
        [(0, outer_train.date.max(), outer_test.date.max(), outer_train, outer_test)])
    monkeypatch.setattr(HarvestVolumeForecaster, "_N_ESTIMATORS", 2)
    monkeypatch.setattr(PriceForecaster, "_N_ESTIMATORS", 2)
    monkeypatch.setitem(HarvestVolumeForecaster._LGB_PARAMS_BASE, "num_threads", 1)
    monkeypatch.setitem(PriceForecaster._LGB_PARAMS, "num_threads", 1)
    original = PriceForecaster.train_and_select
    def select(self, fit, calibration):
        assert fit.date.max() < calibration.date.min()
        assert calibration.date.max() < outer_test.date.min()
        return original(self, fit, calibration)
    monkeypatch.setattr(PriceForecaster, "train_and_select", select)
    result = backtest.run_walk_forward_evaluation(data, ["big_onion"])
    assert result["big_onion"]["a2_price_forecast"]["eval_points"] == 6
