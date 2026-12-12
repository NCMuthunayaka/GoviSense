"""Forecast from an observed origin without reading future target features.

Unknown future weather, planting, yields and imports use persistence scenarios.
These are conditional projections, not observed inputs or calibrated long-range
probabilities. Callers must expose those assumptions with the forecast.
"""
from dataclasses import dataclass

import pandas as pd

from govisense.data.clean import engineer_features
from govisense.config import settings


PRODUCTION_MAX_FORECAST_MONTHS = 24
DEMONSTRATION_MAX_FORECAST_MONTHS = 60


@dataclass
class ForecastStep:
    row: pd.Series
    supply: object
    price: object


def forecast_from_origin(history, supply_model, price_model, months):
    max_months = (
        DEMONSTRATION_MAX_FORECAST_MONTHS
        if settings.allow_stale_forecasts
        else PRODUCTION_MAX_FORECAST_MONTHS
    )
    if history.empty or not 1 <= months <= max_months:
        raise ValueError(
            f"A nonempty history and a horizon of 1..{max_months} months are required"
        )
    history = history.sort_values("date").copy()
    numeric_columns = history.select_dtypes(include="number").columns
    if history["crop"].nunique() != 1:
        raise ValueError("Forecast one crop at a time")
    periods = pd.to_datetime(history["date"]).dt.to_period("M")
    if periods.duplicated().any() or len(pd.period_range(periods.min(), periods.max(), freq="M")) != len(periods):
        raise ValueError("Monthly history must be contiguous and unique")
    steps = []
    for horizon in range(1, months + 1):
        future = history.iloc[-1].copy()
        future["date"] = (pd.Timestamp(future["date"]).to_period("M") + 1).to_timestamp()
        future["month"] = future["date"].month
        future["year_month"] = future["date"].strftime("%Y-%m")
        future["source"] = "projection"
        future["harvest_volume_mt"] = float("nan")
        future["wholesale_price_rs_kg"] = float("nan")
        candidate = pd.concat([history, future.to_frame().T], ignore_index=True)
        candidate["date"] = pd.to_datetime(candidate["date"])
        for column in numeric_columns:
            candidate[column] = pd.to_numeric(candidate[column], errors="raise")
        row = engineer_features(candidate).iloc[-1]
        supply = supply_model.predict_row(row)
        price = price_model.forecast_step(row, horizon=horizon)
        future["harvest_volume_mt"] = supply.point_forecast
        future["wholesale_price_rs_kg"] = price.best_forecast
        # Preserve the last observed retail/wholesale ratio as a scenario.
        previous = history.iloc[-1]
        wholesale = float(previous["wholesale_price_rs_kg"])
        if "retail_price_rs_kg" in future and wholesale > 0:
            future["retail_price_rs_kg"] = float(previous["retail_price_rs_kg"]) / wholesale * price.best_forecast
        history = pd.concat([history, future.to_frame().T], ignore_index=True)
        steps.append(ForecastStep(row=row, supply=supply, price=price))
    return steps
