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
    result = advisor.farmer_top3_recommendations(as_of=date(2026, 11, 10), land_ha=1.0)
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
    result = advisor.farmer_top3_recommendations(as_of=date(2026, 11, 10), land_ha=1.0)
    assert all(c["crop_id"] != "brinjal" for c in result["top3"])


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
    assert len(result["steps"]) == 16
    assert result["steps"][0].row.year_month == "2024-12"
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
