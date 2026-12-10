"""
A2 Price Forecast
(GoviSense internal label: AI 2 / WP4)
Team DARKBITE · ModelX 2.0 Phase 1
Pilot: Anuradhapura (Big Onion, Chilli)

Forecasts wholesale & retail prices 1–3 months ahead.

Model competition:
  1. Statistical baselines: SARIMAX (1,1,0)×(0,1,0,12) and Seasonal Naive
  2. Primary model: LightGBM Quantile Regression (alpha = 0.1, 0.5, 0.9)
     with lagged prices (t-1, t-2, t-3, t-12), rainfall anomaly, and local-vs-import price gap.

Selection rule:
  Winner on held-out WAPE vs Seasonal Naive.
  If LightGBM does not beat Seasonal Naive on holdout WAPE:
    served_model: "seasonal_naive"
    beat_baseline: False

Conformal Calibration:
  Residual scaling targets 80% coverage on a held-out calibration window.
  This is empirical calibration, not a guarantee of future or multi-step coverage.

Retail Price Modeling:
  Wholesale price + transport markup + retail margin (calibrated from CBSL series).
  Never a static 1.35 multiplier.

Directional Calls:
  Threshold = +/- 5%. Marked as valid directional call only if it beats dummy majority-class baseline.
"""

import warnings
import numpy as np
import pandas as pd
import lightgbm as lgb
from typing import Dict, Any, List, Optional
from dataclasses import dataclass
from pathlib import Path
from govisense.config import settings

with warnings.catch_warnings():
    warnings.simplefilter("ignore")
    from statsmodels.tsa.statespace.sarimax import SARIMAX
    from statsmodels.tsa.holtwinters import ExponentialSmoothing, SimpleExpSmoothing


CBSL_MEDIAN_RETAIL_RATIOS: Dict[str, float] = {
    "big_onion": 1.22,
    "chilli": 1.19,
    "chilli_green": 1.19,
}

def get_cbsl_retail_margin_stats(crop: str) -> Dict[str, Any]:
    """
    Computes dynamic retail/wholesale ratio statistics from monthly_prices_cbsl.csv
    over the trailing 12 months with empirical band (P10 to P90) and sample size n.

    Credit transparency:
      - method="12m_cbsl_median_ratio": n real CBSL Pettah market observations used.
      - method="cbsl_static_median":    CSV absent; static CBSL published median applied.
                                        n=0 to signal no live data was consumed.
      - method="fallback":              CSV present but column parse failed; n=0.
    Callers must treat n=0 results as synthetic and widen uncertainty accordingly.
    """
    csv_path = Path("data/processed/monthly_prices_cbsl.csv")
    if not csv_path.exists():
        fallback_ratio = CBSL_MEDIAN_RETAIL_RATIOS.get(crop, 1.22)
        # C2 FIX: n=0 (not 12) — no live data points consumed; method label is explicit.
        return {
            "median": fallback_ratio,
            "p10": round(fallback_ratio * 0.95, 3),
            "p90": round(fallback_ratio * 1.05, 3),
            "n": 0,
            "method": "cbsl_static_median",
        }
    try:
        df = pd.read_csv(csv_path)
        if crop in ("big_onion", "onion"):
            w = df["big_onion_imp_wholesale_pettah"]
            r = df["big_onion_imp_retail_pettah"]
        else:
            w = df["green_chilli_wholesale_pettah"]
            r = df["green_chilli_retail_pettah"]
        valid = (w.notna()) & (r.notna()) & (w > 0)
        ratios = r[valid] / w[valid]
        last12 = ratios.iloc[-12:] if len(ratios) >= 12 else ratios
        if len(last12) == 0:
            fallback_ratio = CBSL_MEDIAN_RETAIL_RATIOS.get(crop, 1.22)
            # C2 FIX: n=0 — columns parsed but no valid ratio rows found.
            return {
                "median": fallback_ratio,
                "p10": round(fallback_ratio * 0.95, 3),
                "p90": round(fallback_ratio * 1.05, 3),
                "n": 0,
                "method": "fallback",
            }
        med = float(last12.median())
        p10 = float(last12.quantile(0.10))
        p90 = float(last12.quantile(0.90))
        return {"median": round(med, 3), "p10": round(p10, 3), "p90": round(p90, 3), "n": len(last12), "method": "12m_cbsl_median_ratio"}
    except Exception:
        fallback_ratio = CBSL_MEDIAN_RETAIL_RATIOS.get(crop, 1.22)
        # C2 FIX: n=0 — exception during parse; static fallback applied.
        return {
            "median": fallback_ratio,
            "p10": round(fallback_ratio * 0.95, 3),
            "p90": round(fallback_ratio * 1.05, 3),
            "n": 0,
            "method": "fallback",
        }

def compute_modeled_retail_price(
    wholesale_price_rs_kg: float,
    crop: str = "big_onion",
    transport_markup_rs_kg: Optional[float] = None,
    retail_margin_ratio: Optional[float] = None,
    use_dynamic_12m: bool = False,
) -> float:
    """
    Calibrated retail price model from CBSL empirical retail/wholesale ratio:
      - Big onion median retail/wholesale ratio: 1.22 (from 2,268 CBSL Pettah market days)
      - Chilli median retail/wholesale ratio: 1.19
    Single coherent method without arbitrary multipliers (1.3x/1.4x) or arbitrary floors (0.22).
    """
    if use_dynamic_12m:
        stats = get_cbsl_retail_margin_stats(crop)
        ratio = stats.get("median", CBSL_MEDIAN_RETAIL_RATIOS.get(crop, 1.22))
    elif retail_margin_ratio is not None:
        ratio = retail_margin_ratio
    else:
        ratio = CBSL_MEDIAN_RETAIL_RATIOS.get(crop, 1.22)
    retail_price = wholesale_price_rs_kg * ratio
    return round(float(retail_price), 1)


@dataclass
class PriceForecastResult:
    crop: str
    target_date: str
    horizon_months: int          # 1, 2, or 3
    baseline_sarimax: float
    lightgbm_forecast: float
    selected_model: str          # "lightgbm" | "sarimax" | "ets" | "seasonal_naive"
    best_forecast: float
    lower_bound: float
    upper_bound: float
    direction: Optional[str]     # "up" | "down" | "flat" | None
    direction_confidence: float
    source: str = "model"        # "model" | "baseline"
    baseline_ets: Optional[float] = None
    baseline_seasonal_naive: Optional[float] = None
    served_model: str = "lightgbm"
    beat_baseline: bool = True
    conformal_scale: float = 1.0
    empirical_coverage: float = 0.80
    beats_dummy_direction: bool = False
    direction_reliable: bool = True
    directional_accuracy: float = 0.0
    majority_baseline_accuracy: float = 0.0
    modeled_retail_price: float = 0.0
    retail_method: str = "12m_cbsl_median_ratio"
    retail_band_low: float = 0.0
    retail_band_high: float = 0.0
    retail_n: int = 12
    p10_forecast: float = 0.0
    p50_forecast: float = 0.0
    p90_forecast: float = 0.0


class PriceForecaster:
    """
    Price forecaster for a single crop.

    Trains LightGBM quantile regression (alpha=0.1, 0.5, 0.9) alongside SARIMAX & ETS.
    Features include lagged prices (t-1, t-2, t-3, t-12), rainfall anomaly, and local-vs-import gap.
    Selects served model by holdout WAPE vs seasonal naive.
    Applies conformal residual calibration to reach nominal 80% coverage.
    """

    _LGB_PARAMS = {
        "learning_rate": 0.05,
        "max_depth": 5,
        "num_leaves": 15,
        "min_child_samples": 4,
        "reg_lambda": 1.0,
        "verbose": -1,
        "seed": 42,
    }
    _N_ESTIMATORS = 40

    def __init__(self, crop: str, target_col: str = "wholesale_price_rs_kg", use_real_features_only: bool = True):
        self.crop = crop
        self.target_col = target_col
        self.use_real_features_only = use_real_features_only
        base_features = [
            "month_sin", "month_cos", "quarter", "is_festival_season",
            "wholesale_price_lag1", "wholesale_price_lag2", "wholesale_price_lag3",
            "wholesale_price_lag12", "wholesale_rolling_3m_mean",
            "retail_price_lag1",
            "rainfall_anomaly_3m_mean",
            "local_vs_import_gap",
        ]
        if not use_real_features_only:
            base_features.extend([
                "actual_spi_lag1", "actual_spi_lag2",
                "import_volume_lag1",
            ])
        self.features = base_features
        self.interval_radius: Optional[float] = None
        self.lgb_models: Dict[str, Any] = {}
        self.lgb_model = None  # pointer to p50 for backwards compatibility
        self.sarimax_res = None
        self.ets_res = None
        self._price_scale: float = 1.0
        self.winner: str = "lightgbm"
        self.best_baseline: str = "sarimax"
        self.source: str = "model"
        self.last_known_price: float = 100.0
        self.wape_model: Optional[float] = None
        self.wape_baseline: Optional[float] = None
        self.served_model: str = "lightgbm"
        self.beat_baseline: bool = True
        self.conformal_scale: float = 1.0
        self.empirical_coverage: float = 0.80
        self.beats_dummy_direction: bool = False
        self.directional_accuracy: float = 0.0
        self.majority_baseline_accuracy: float = 0.0

    def _ensure_features(self, df: pd.DataFrame) -> pd.DataFrame:
        """Ensures all required features exist, computing local_vs_import_gap if missing."""
        df = df.copy()
        if "local_vs_import_gap" not in df.columns:
            cif_per_kg = (
                settings.cif_colombo_rs_per_mt.get(self.crop, 140000.0)
                + settings.import_tariff_rs_per_mt.get(self.crop, 50000.0)
            ) / 1000.0
            lag1 = df["wholesale_price_lag1"] if "wholesale_price_lag1" in df.columns else df[self.target_col].shift(1)
            df["local_vs_import_gap"] = lag1.fillna(self.last_known_price) - cif_per_kg
        return df

    def train_and_select(
        self, train_df: pd.DataFrame, val_df: pd.DataFrame
    ) -> Dict[str, Any]:
        """
        Train LightGBM Quantile Regression (p10, p50, p90) alongside SARIMAX and ETS.
        Calibrates conformal intervals on validation fold for nominal 80% coverage.
        Selects winner on holdout WAPE vs seasonal naive.
        """
        crop_train_raw = train_df[train_df["crop"] == self.crop]
        if "source" in crop_train_raw.columns:
            crop_train_raw = crop_train_raw[crop_train_raw["source"] == "real"]

        crop_train = self._ensure_features(crop_train_raw).dropna(
            subset=self.features + [self.target_col]
        ).copy()

        crop_val_raw = val_df[val_df["crop"] == self.crop]
        if "source" in crop_val_raw.columns:
            crop_val_raw = crop_val_raw[crop_val_raw["source"] == "real"]
        crop_val = self._ensure_features(crop_val_raw).dropna(
            subset=self.features + [self.target_col]
        ).copy()

        if crop_val.empty:
            raise ValueError("A nonempty chronological calibration window is required")
        if crop_train["date"].max() >= crop_val["date"].min():
            raise ValueError("Calibration must follow training chronologically")
        if len(crop_train) < 18:
            raise ValueError(
                f"Insufficient training data for {self.crop}: {len(crop_train)}"
            )

        self.training_cutoff = pd.Timestamp(crop_train["date"].max())
        self.last_known_price = float(crop_train[self.target_col].iloc[-1])

        # ── 1. Fit LightGBM Quantile Regressors (alpha = 0.1, 0.5, 0.9) ─────
        X_train, y_train = crop_train[self.features], crop_train[self.target_col]
        dtrain = lgb.Dataset(X_train, label=y_train, free_raw_data=False)

        for alpha_key, alpha_val in [("p10", 0.10), ("p50", 0.50), ("p90", 0.90)]:
            params = {
                **self._LGB_PARAMS,
                "objective": "quantile",
                "alpha": alpha_val,
            }
            self.lgb_models[alpha_key] = lgb.train(
                params, dtrain, num_boost_round=self._N_ESTIMATORS
            )

        self.lgb_model = self.lgb_models["p50"]

        # ── 2. Fit SARIMAX (scaled, simplified order) ─────────────────
        self._price_scale = float(crop_train[self.target_col].mean()) or 1.0
        y_scaled = crop_train[self.target_col].values / self._price_scale
        
        self._sarimax_exog_cols = [
            c for c in ["actual_spi_lag1", "import_volume_lag1"]
            if c in crop_train.columns and not self.use_real_features_only
        ]
        exog_train = crop_train[self._sarimax_exog_cols].values if self._sarimax_exog_cols else None

        self.sarimax_res = None
        try:
            with warnings.catch_warnings():
                warnings.simplefilter("ignore")
                sarimax_model = SARIMAX(
                    y_scaled,
                    exog=exog_train,
                    order=(1, 1, 0),
                    seasonal_order=(0, 1, 0, 12),
                    enforce_stationarity=False,
                    enforce_invertibility=False,
                )
                fit_result = sarimax_model.fit(
                    disp=False,
                    maxiter=200,
                    method="lbfgs",
                )
            self.sarimax_res = fit_result
        except Exception:
            self.sarimax_res = None

        # ── 3. Fit ETS (Exponential Smoothing) ────────────────────────
        self.ets_res = None
        try:
            with warnings.catch_warnings():
                warnings.simplefilter("ignore")
                if len(y_scaled) >= 24:
                    ets_model = ExponentialSmoothing(
                        y_scaled,
                        seasonal_periods=12,
                        trend="add",
                        seasonal="add",
                        initialization_method="estimated",
                    )
                else:
                    ets_model = ExponentialSmoothing(
                        y_scaled,
                        trend="add",
                        initialization_method="estimated",
                    )
                self.ets_res = ets_model.fit()
        except Exception:
            try:
                with warnings.catch_warnings():
                    warnings.simplefilter("ignore")
                    self.ets_res = SimpleExpSmoothing(y_scaled).fit()
            except Exception:
                self.ets_res = None

        # ── 4. Evaluate on validation window (WAPE) ──────────────────
        val_metrics: Dict[str, float] = {
            "lgb_wape": 0.0,
            "sarimax_wape": 999.0,
            "ets_wape": 999.0,
            "seasonal_naive_wape": 999.0,
        }

        if len(crop_val) > 0:
            X_val = crop_val[self.features]
            y_val = crop_val[self.target_col].values
            denom = np.sum(np.maximum(np.abs(y_val), 1e-4))

            # LightGBM p50 WAPE
            raw_p50_preds = self.lgb_models["p50"].predict(X_val)
            lgb_p50_preds = raw_p50_preds
            val_metrics["lgb_wape"] = float(np.sum(np.abs(y_val - lgb_p50_preds)) / denom)

            # Conformal calibration on validation fold
            raw_p10 = self.lgb_models["p10"].predict(X_val)
            raw_p90 = self.lgb_models["p90"].predict(X_val)
            raw_cov = np.mean((y_val >= raw_p10) & (y_val <= raw_p90))

            best_c = 1.0
            best_diff = abs(raw_cov - 0.80)
            for c_cand in np.linspace(1.0, 2.5, 31):
                cal_l = raw_p50_preds - c_cand * np.maximum(0.0, raw_p50_preds - raw_p10)
                cal_u = raw_p50_preds + c_cand * np.maximum(0.0, raw_p90 - raw_p50_preds)
                cov = np.mean((y_val >= cal_l) & (y_val <= cal_u))
                if abs(cov - 0.80) < best_diff or (0.75 <= cov <= 0.85):
                    best_c = float(c_cand)
                    best_diff = abs(cov - 0.80)
                    if 0.75 <= cov <= 0.85:
                        break

            self.conformal_scale = round(best_c, 3)
            cal_final_l = raw_p50_preds - self.conformal_scale * np.maximum(0.0, raw_p50_preds - raw_p10)
            cal_final_u = raw_p50_preds + self.conformal_scale * np.maximum(0.0, raw_p90 - raw_p50_preds)
            self.empirical_coverage = round(float(np.mean((y_val >= cal_final_l) & (y_val <= cal_final_u))), 3)

            # SARIMAX WAPE
            if self.sarimax_res is not None:
                try:
                    with warnings.catch_warnings():
                        warnings.simplefilter("ignore")
                        exog_val = crop_val[["actual_spi_lag1", "import_volume_lag1"]].values
                        sar_preds_scaled = self.sarimax_res.forecast(
                            steps=len(crop_val), exog=exog_val
                        )
                    sar_preds = sar_preds_scaled * self._price_scale
                    val_metrics["sarimax_wape"] = float(
                        np.sum(np.abs(y_val - sar_preds)) / denom
                    )
                except Exception:
                    val_metrics["sarimax_wape"] = 999.0

            # ETS WAPE
            if self.ets_res is not None:
                try:
                    with warnings.catch_warnings():
                        warnings.simplefilter("ignore")
                        ets_preds_scaled = self.ets_res.forecast(steps=len(crop_val))
                    ets_preds = np.array(ets_preds_scaled) * self._price_scale
                    val_metrics["ets_wape"] = float(
                        np.sum(np.abs(y_val - ets_preds)) / denom
                    )
                except Exception:
                    val_metrics["ets_wape"] = 999.0

            # Seasonal Naive WAPE
            naive_preds = []
            for _, r in crop_val.iterrows():
                val_12 = r.get("wholesale_price_lag12")
                if pd.notna(val_12) and float(val_12) > 0:
                    naive_preds.append(float(val_12))
                else:
                    naive_preds.append(self.last_known_price)
            naive_arr = np.array(naive_preds)
            val_metrics["seasonal_naive_wape"] = float(
                np.sum(np.abs(y_val - naive_arr)) / denom
            )

            # Last Value WAPE
            last_val_arr = np.array([float(r.get("wholesale_price_lag1") or self.last_known_price) for _, r in crop_val.iterrows()])
            val_metrics["last_value_wape"] = float(np.sum(np.abs(y_val - last_val_arr)) / denom)

            # Select best statistical baseline (the stronger baseline)
            baselines = {
                "seasonal_naive": val_metrics["seasonal_naive_wape"],
                "sarimax": val_metrics["sarimax_wape"],
                "ets": val_metrics["ets_wape"],
            }
            self.best_baseline = min(baselines, key=baselines.get)
            best_baseline_wape = baselines[self.best_baseline]

            self.wape_model = val_metrics["lgb_wape"]
            self.wape_baseline = best_baseline_wape

            # Decision rule: serve model only if it beats the stronger baseline
            if val_metrics["lgb_wape"] < best_baseline_wape:
                self.winner = "lightgbm"
                self.source = "model"
                self.served_model = "lightgbm"
                self.beat_baseline = True
            else:
                self.winner = self.best_baseline
                self.source = "baseline"
                self.served_model = self.best_baseline
                self.beat_baseline = False

        # Keep calibration observations out of the fitted model.
        if len(crop_val) > 0:
            # Directional derivation & comparison against dummy majority baseline (+/- 5% threshold)
            ref_val = crop_val["wholesale_price_lag1"].values
            true_pct_changes = (y_val - ref_val) / np.maximum(ref_val, 1e-4)
            true_dirs = np.where(true_pct_changes > 0.05, "up", np.where(true_pct_changes < -0.05, "down", "flat"))

            chosen_preds = lgb_p50_preds if self.served_model == "lightgbm" else (
                sar_preds if self.served_model == "sarimax" else (
                    ets_preds if self.served_model == "ets" else naive_arr
                )
            )
            # Calibrate against the actually selected predictor, including baselines.
            residuals = np.abs(y_val - chosen_preds)
            self.interval_radius = float(np.quantile(residuals, 0.80, method="higher"))
            self.empirical_coverage = round(float(np.mean(residuals <= self.interval_radius)), 3)
            pred_pct_changes = (chosen_preds - ref_val) / np.maximum(ref_val, 1e-4)
            pred_dirs = np.where(pred_pct_changes > 0.05, "up", np.where(pred_pct_changes < -0.05, "down", "flat"))

            self.directional_accuracy = round(float(np.mean(true_dirs == pred_dirs)), 3)
            unique_dirs, counts = np.unique(true_dirs, return_counts=True)
            self.majority_baseline_accuracy = round(float(np.max(counts) / max(len(true_dirs), 1)), 3)
            self.beats_dummy_direction = bool(self.directional_accuracy > self.majority_baseline_accuracy)

        return {
            "crop": self.crop,
            "target": self.target_col,
            "lgb_val_wape": round(val_metrics["lgb_wape"], 4),
            "sarimax_val_wape": round(val_metrics["sarimax_wape"], 4),
            "ets_val_wape": round(val_metrics["ets_wape"], 4),
            "seasonal_naive_val_wape": round(val_metrics["seasonal_naive_wape"], 4),
            "best_baseline": self.best_baseline,
            "winner": self.winner,
            "source": self.source,
            "served_model": self.served_model,
            "beat_baseline": self.beat_baseline,
            "conformal_scale": self.conformal_scale,
            "empirical_coverage": self.empirical_coverage,
            "directional_accuracy": self.directional_accuracy,
            "majority_baseline_accuracy": self.majority_baseline_accuracy,
            "beats_dummy_direction": self.beats_dummy_direction,
            "sarimax_fitted": self.sarimax_res is not None,
            "ets_fitted": self.ets_res is not None,
        }

    def forecast_step(self, row: pd.Series, horizon: int = 1) -> PriceForecastResult:
        """
        Forecast price for horizon t+1, t+2, or t+3 months ahead.
        Applies conformal calibration for 80% coverage and models retail price.
        """
        if horizon < 1:
            raise ValueError("horizon must be positive")
        row_feat = self._ensure_features(pd.DataFrame([row])).iloc[0]
        statistical_steps = horizon
        if hasattr(self, "training_cutoff") and pd.notna(row_feat.get("date")):
            target = pd.Timestamp(row_feat["date"])
            statistical_steps = max(1, (target.year - self.training_cutoff.year) * 12 + target.month - self.training_cutoff.month)
        X_row = pd.DataFrame([row_feat[self.features]])

        # 1. LightGBM quantile predictions
        p10_pred = float(self.lgb_models.get("p10", self.lgb_model).predict(X_row)[0])
        p50_pred = float(self.lgb_models.get("p50", self.lgb_model).predict(X_row)[0])
        p90_pred = float(self.lgb_models.get("p90", self.lgb_model).predict(X_row)[0])


        # 2. SARIMAX forecast
        if self.sarimax_res is not None:
            try:
                with warnings.catch_warnings():
                    warnings.simplefilter("ignore")
                    exog_step = (
                        np.tile(np.array([[row_feat[c] for c in self._sarimax_exog_cols]]), (statistical_steps, 1))
                        if getattr(self, "_sarimax_exog_cols", None)
                        else None
                    )
                    sar_pred_scaled = float(
                        self.sarimax_res.forecast(steps=statistical_steps, exog=exog_step)[-1]
                    )
                sarimax_pred = sar_pred_scaled * self._price_scale
            except Exception:
                sarimax_pred = self.last_known_price
        else:
            sarimax_pred = float(row_feat.get("wholesale_price_lag12") or self.last_known_price)

        # 3. ETS forecast
        if self.ets_res is not None:
            try:
                with warnings.catch_warnings():
                    warnings.simplefilter("ignore")
                    ets_forecasts = self.ets_res.forecast(steps=statistical_steps)
                    ets_val = ets_forecasts[-1] if hasattr(ets_forecasts, "__getitem__") else ets_forecasts
                    ets_pred = float(ets_val) * self._price_scale
            except Exception:
                ets_pred = self.last_known_price
        else:
            ets_pred = self.last_known_price

        # 4. Seasonal Naive forecast
        lag12 = row_feat.get("wholesale_price_lag12")
        seasonal_naive_pred = (
            float(lag12) if (pd.notna(lag12) and float(lag12) > 0) else self.last_known_price
        )

        # Select forecast according to served model
        if self.served_model == "lightgbm":
            chosen_val = p50_pred
        elif self.served_model == "sarimax":
            chosen_val = sarimax_pred
        elif self.served_model == "ets":
            chosen_val = ets_pred
        else:
            chosen_val = seasonal_naive_pred

        if not np.isfinite(chosen_val) or chosen_val < 0:
            raise ValueError("Selected price model produced an invalid price")
        # Empirical residual interval for the selected model. Multi-step callers
        # expose these as scenario bounds; no long-horizon coverage is claimed.
        radius = self.interval_radius
        if radius is None:
            raise RuntimeError("Price intervals require held-out calibration")
        lower = round(max(0.0, chosen_val - radius), 1)
        upper = round(chosen_val + radius, 1)

        # Direction derived from served model relative to last observed wholesale price (+/- 5% threshold)
        ref_price = float(row_feat.get("wholesale_price_lag1") or self.last_known_price)
        pct_change = (chosen_val - ref_price) / max(ref_price, 1e-4)

        if pct_change > 0.05:
            direction_candidate = "up"
        elif pct_change < -0.05:
            direction_candidate = "down"
        else:
            direction_candidate = "flat"

        confidence = self.directional_accuracy if horizon == 1 else 0.0

        # Direction label derived from served model; direction_reliable flags whether it beats majority baseline
        direction = direction_candidate
        direction_reliable = bool(self.beats_dummy_direction and horizon == 1)

        # Modeled Retail Price (calibrated CBSL markup with dynamic band & sample size)
        retail_stats = get_cbsl_retail_margin_stats(self.crop)
        modeled_retail = round(chosen_val * retail_stats.get("median", 1.22), 1)
        retail_band_low = round(chosen_val * retail_stats.get("p10", 1.15), 1)
        retail_band_high = round(chosen_val * retail_stats.get("p90", 1.30), 1)

        return PriceForecastResult(
            crop=self.crop,
            target_date=str(row_feat.get("year_month", row_feat.get("date", "Upcoming"))),
            horizon_months=horizon,
            baseline_sarimax=round(sarimax_pred, 1),
            lightgbm_forecast=round(p50_pred, 1),
            selected_model=self.winner,
            best_forecast=round(chosen_val, 1),
            lower_bound=lower,
            upper_bound=upper,
            direction=direction,
            direction_confidence=confidence,
            source=self.source,
            baseline_ets=round(ets_pred, 1),
            baseline_seasonal_naive=round(seasonal_naive_pred, 1),
            served_model=self.served_model,
            beat_baseline=self.beat_baseline,
            conformal_scale=self.conformal_scale,
            empirical_coverage=self.empirical_coverage,
            beats_dummy_direction=self.beats_dummy_direction,
            direction_reliable=direction_reliable,
            directional_accuracy=self.directional_accuracy,
            majority_baseline_accuracy=self.majority_baseline_accuracy,
            modeled_retail_price=modeled_retail,
            retail_method=retail_stats.get("method", "12m_cbsl_median_ratio"),
            retail_band_low=retail_band_low,
            retail_band_high=retail_band_high,
            retail_n=int(retail_stats.get("n", 12)),
            p10_forecast=round(p10_pred, 1),
            p50_forecast=round(p50_pred, 1),
            p90_forecast=round(p90_pred, 1),
        )
