"""Date-bounded market scenarios for the farmer advisor."""
from functools import lru_cache

import pandas as pd

from govisense.data.clean import engineer_features, load_monthly_dataset
from govisense.config import settings
from govisense.models.forecast_origin import forecast_from_origin
from govisense.models.harvest_volume import HarvestVolumeForecaster
from govisense.models.a2_price_forecast import PriceForecaster


@lru_cache(maxsize=16)
def advisor_projection(crop, as_of, data_version):
    # data_version participates in the cache key so refreshed observations invalidate it.
    if crop not in ("big_onion", "chilli"):
        return {"reason": "unsupported_crop", "steps": []}
    raw = load_monthly_dataset()
    boundary = pd.Timestamp(as_of).to_period("M").to_timestamp()
    raw = raw[(raw["crop"] == crop) & (pd.to_datetime(raw["date"]) < boundary)].copy()
    if "source" in raw:
        # In demo mode, retain the explicitly identified anchor and market-
        # closure interpolation rows so lag features remain calendar-aligned.
        # The A1/A2 training methods still train and calibrate on real rows only.
        accepted_sources = (
            ("real", "anchor", "interpolated")
            if settings.allow_stale_forecasts
            else ("real",)
        )
        raw = raw[raw["source"].isin(accepted_sources)]
    if "is_demo" in raw:
        raw = raw[~raw["is_demo"].fillna(True).astype(bool)]
    if raw.empty:
        return {"reason": "no_observations", "steps": []}
    cutoff = pd.Timestamp(raw["date"].max())
    age = (pd.Timestamp(as_of) - (cutoff + pd.offsets.MonthEnd(0))).days
    metadata = {"cutoff": cutoff.date().isoformat(), "age_days": max(0, age)}
    if age > 90 and not settings.allow_stale_forecasts:
        return {**metadata, "reason": "stale_observations", "steps": []}
    features = engineer_features(raw)
    split = cutoff - pd.DateOffset(months=6)
    fit = features[features["date"] <= split]
    calibration = features[features["date"] > split]
    supply = HarvestVolumeForecaster(crop)
    supply.train(fit)
    supply.evaluate_test_set(calibration)
    price = PriceForecaster(crop)
    price.train_and_select(fit, calibration)
    # Farmer screens show a rolling 12-month price outlook starting at the
    # requested month. Forecast enough periods to cover that window and the
    # harvest period it contains, counting forward from the actual data cutoff.
    requested_end = boundary.to_period("M") + 11
    horizon = max(1, (requested_end.year - cutoff.year) * 12 + requested_end.month - cutoff.month)
    max_horizon = 60 if settings.allow_stale_forecasts else 24
    if horizon > max_horizon:
        return {
            **metadata,
            "reason": "required_horizon_exceeds_limit",
            "steps": [],
            "required_horizon_months": horizon,
            "max_horizon_months": max_horizon,
        }
    steps = forecast_from_origin(raw, supply, price, horizon)
    projection_mode = "demonstration" if settings.allow_stale_forecasts else "production"
    return {
        **metadata,
        "reason": None,
        "steps": steps,
        "horizon_months": horizon,
        "projection_mode": projection_mode,
        "forecast_label": "Demonstration projection" if settings.allow_stale_forecasts else "Forecast",
        "history_sources": sorted(raw["source"].dropna().unique().tolist()) if "source" in raw else [],
    }
