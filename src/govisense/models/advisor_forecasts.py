"""Date-bounded market scenarios for the farmer advisor."""
from functools import lru_cache

import pandas as pd

from govisense.data.clean import engineer_features, load_monthly_dataset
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
        raw = raw[raw["source"] == "real"]
    if "is_demo" in raw:
        raw = raw[~raw["is_demo"].fillna(True).astype(bool)]
    if raw.empty:
        return {"reason": "no_observations", "steps": []}
    cutoff = pd.Timestamp(raw["date"].max())
    age = (pd.Timestamp(as_of) - (cutoff + pd.offsets.MonthEnd(0))).days
    metadata = {"cutoff": cutoff.date().isoformat(), "age_days": max(0, age)}
    if age > 90:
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
    steps = forecast_from_origin(raw, supply, price, 16)
    return {**metadata, "reason": None, "steps": steps}
