"""
Farmer Advisor & Mobile Application Router
Team DARKBITE · ModelX 2.0 Proposal Specification
Provides Crop Suitability Scorer Top 3 recommendations, 110% oversupply stop rule,
12-month expected price bands (P10-P90), and pseudonymous farmer profile management.
"""

from __future__ import annotations

import logging
import math
import pandas as pd
from datetime import date, datetime, timezone
from typing import Optional, Dict, Any, Literal

from fastapi import APIRouter, Body, Depends, HTTPException, Query, status
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session
from sqlalchemy import func

from govisense.api.deps import get_db, require_farmer, get_optional_current_user
from govisense.config import settings
from govisense.db.lookups import (
    normalize_irrigation_code,
    normalize_lang_code,
    normalize_soil_code,
    resolve_division_id,
)
from govisense.db.session import get_session
from govisense.db.models import (
    FarmerProfileModel,
    PlantingReportModel,
    HarvestReportModel,
    DistrictModel,
)
from govisense.feedback.planting_reports import PlantingReportStore
from govisense.models.suitability_scorer import SuitabilityScorer
from govisense.models.demand_estimator import DemandEstimator
from govisense.models.a3_supply_pressure import SupplyPressureEngine
from govisense.models.target_area import TargetAreaCalculator
from govisense.models.advisor_forecasts import advisor_projection
from govisense.data.crop_requirements import get_crop_requirements
from govisense.provenance import compute_data_version, compute_model_version, get_git_commit, compute_dataset_provenance

logger = logging.getLogger("govisense.api.farmer")
router = APIRouter(prefix="", tags=["Farmer Advisor"])

_CROP_TAMIL_NAMES: Dict[str, str] = {
    "big_onion": "பெரிய வெங்காயம்",
    "chilli_green": "பச்சை மிளகாய்",
    "chilli": "பச்சை மிளகாய்",
    "tomato": "தக்காளி",
    "brinjal": "கத்தரிக்காய்",
    "bitter_gourd": "பாகற்காய்",
    "snake_gourd": "புடலங்காய்",
    "long_bean": "பயத்தங்காய்",
    "cowpea": "கௌபீ",
    "sesame": "எள்",
    "mung_bean": "பாசிப்பயறு",
    "green_gram": "பாசிப்பயறு",
}

suitability_scorer = SuitabilityScorer()
demand_estimator = DemandEstimator()
spi_engine = SupplyPressureEngine()
target_area_calc = TargetAreaCalculator()
report_store = PlantingReportStore()


class FarmerProfileCreateOrUpdate(BaseModel):
    pseudonymous_id: str
    district: str = Field(..., min_length=1)
    divisional_secretariat: Optional[str] = None
    total_land_ha: float = Field(..., gt=0.0, le=100.0)
    irrigation_type: Literal["rainfed", "irrigated", "major_irrigation", "minor_tank", "agro_well"]
    irrigation_subtype: Optional[str] = None
    soil_type: Optional[str] = None
    soil_ph: Optional[float] = Field(None, ge=0, le=14)
    water_source: Optional[Literal["rainfall", "canal_tank", "well", "other"]] = None
    water_reliability: Optional[Literal["reliable", "limited", "uncertain"]] = None
    planting_month: Optional[int] = Field(None, ge=1, le=12)
    conditions_confirmed: bool = False
    consent_given: bool = True
    language: str = "si"


@router.get("/api/farmer/crops")
def list_farmer_crop_catalog():
    """Return crop choices from the validated agronomic requirements catalog."""
    crops = get_crop_requirements()
    return {
        "crops": [
            {
                "crop_id": requirement.crop_id,
                "crop_name": requirement.crop_name_en,
                "crop_name_si": requirement.crop_name_si,
                "crop_name_ta": _CROP_TAMIL_NAMES.get(requirement.crop_id, requirement.crop_name_en),
                "planting_months": requirement.planting_months(),
                "duration_months": requirement.duration_months,
            }
            for requirement in crops.values()
        ],
        "data_available": bool(crops),
        "is_demo": False,
        "source_type": "crop_requirements_catalog",
    }


@router.get("/api/farmer/top3", dependencies=[Depends(require_farmer)])
def farmer_top3_recommendations(
    farmer_id: Optional[str] = Query(None),
    soil_ph: Optional[float] = Query(None, ge=0, le=14),
    soil_type: Optional[str] = Query(None),
    irrigation_type: Optional[str] = Query(None),
    irrigation_subtype: Optional[str] = Query(None),
    district: Optional[str] = Query(None),
    divisional_secretariat: Optional[str] = Query(None),
    land_area_ha: Optional[float] = Query(None, gt=0, le=100),
    land_ha: Optional[float] = Query(None, gt=0, le=100),
    season: Optional[str] = Query(None),
    planting_month: Optional[int] = Query(None, ge=1, le=12),
    current_month: Optional[int] = Query(None, ge=1, le=12),
    is_rainfed: Optional[bool] = Query(None),
    annual_rainfall_mm: Optional[float] = Query(None, ge=0, le=10000),
    avg_temp_c: Optional[float] = Query(None, ge=-20, le=60),
    zone: Optional[str] = Query(None),
    water_source: Optional[str] = Query(None),
    water_reliability: Optional[str] = Query(None),
    water_mm_available: Optional[float] = Query(None, ge=0, le=10000),
    conditions_confirmed: bool = Query(False),
    as_of: Optional[date] = Query(None),
    db: Any = Depends(get_db),
    current_user: Optional[Dict[str, Any]] = Depends(get_optional_current_user),
):
    """
    Farmer Advisor: Returns top 3 crop recommendations based on agronomic suitability,
    market demand, 110% oversupply stop rule, 12-month expected price ranges (P10–P90),
    and expected net profit per acre.
    """
    generated_at = datetime.now(timezone.utc)
    # Direct Python callers predate FastAPI's typed date validation.
    if isinstance(as_of, str):
        try:
            as_of = date.fromisoformat(as_of)
        except ValueError as exc:
            raise HTTPException(status_code=422, detail={"reason_code": "INVALID_AS_OF"}) from exc
    reference_date = as_of if isinstance(as_of, date) else generated_at.date()
    explicit_months = [m for m in (current_month, planting_month) if isinstance(m, int)]
    if any(isinstance(m, bool) or not 1 <= m <= 12 for m in explicit_months):
        raise HTTPException(status_code=422, detail={"reason_code": "INVALID_PLANTING_MONTH"})
    if len(set(explicit_months)) > 1 or (
        isinstance(as_of, date) and any(m != reference_date.month for m in explicit_months)
    ):
        raise HTTPException(status_code=422, detail={"reason_code": "AS_OF_MONTH_CONFLICT"})
    eff_month = explicit_months[0] if explicit_months else reference_date.month
    date_metadata = {
        "as_of": reference_date.isoformat(),
        "generated_at": generated_at.isoformat(),
        "planting_month": eff_month,
    }

    # No farm-specific result until the farmer explicitly confirms the essentials.
    # Old profiles may contain values silently inserted by earlier clients.
    missing = []
    supplied_land = land_ha if isinstance(land_ha, (int, float)) else land_area_ha
    for name, present in (
        ("district", isinstance(district, str) and bool(district.strip())),
        ("land_ha", isinstance(supplied_land, (int, float)) and supplied_land > 0),
        ("planting_month", bool(explicit_months)),
        ("water_source", water_source in ("rainfall", "canal_tank", "well", "other")),
        ("water_reliability", water_reliability in ("reliable", "limited", "uncertain")),
        ("conditions_confirmed", conditions_confirmed is True),
    ):
        if not present:
            missing.append(name)
    if missing:
        return {**date_metadata, "top3": [], "data_available": False,
                "recommendation_level": "general", "setup_required": True,
                "missing_inputs": missing, "source_type": "crop_requirements_catalog",
                "message": "Complete and confirm Farm setup to receive recommendations. No farm conditions have been assumed.",
                "general_suggestions": list_farmer_crop_catalog()["crops"]}

    eff_district = district.strip()
    eff_irrigation = "rainfed" if water_source == "rainfall" else "irrigated"
    season_year = reference_date.year
    default_season = (f"Maha {season_year}/{season_year + 1}" if eff_month >= 9 else
                      f"Maha {season_year - 1}/{season_year}" if eff_month <= 2 else f"Yala {season_year}")
    eff_season = season if isinstance(season, str) else default_season
    user_pid = getattr(current_user, "pseudonymous_id", None) or (
        current_user.get("pseudonymous_id") if isinstance(current_user, dict) else None
    )
    eff_farmer_id = farmer_id if isinstance(farmer_id, str) else (user_pid or "LK-AP-DEFAULT")
    eff_land = supplied_land
    if not math.isfinite(eff_land) or eff_land <= 0:
        raise HTTPException(status_code=422, detail="Land area must be finite and positive")
    eff_rainfed = eff_irrigation == "rainfed"

    area_conditions = {
        "farmer_id": eff_farmer_id,
        "district": eff_district,
        "divisional_secretariat": divisional_secretariat if isinstance(divisional_secretariat, str) else None,
        "soil_ph": soil_ph if isinstance(soil_ph, (int, float)) else None,
        "soil_type": soil_type if isinstance(soil_type, str) else None,
        "irrigation_type": eff_irrigation,
        "irrigation_subtype": irrigation_subtype if isinstance(irrigation_subtype, str) else None,
        "is_rainfed": eff_rainfed,
        "current_month": eff_month,
        "planting_month": eff_month,
        "season": eff_season,
        "annual_rainfall_mm": annual_rainfall_mm if isinstance(annual_rainfall_mm, (int, float)) else None,
        "water_mm_available": water_mm_available if isinstance(water_mm_available, (int, float)) else None,
        "avg_temp_c": avg_temp_c if isinstance(avg_temp_c, (int, float)) else None,
        "zone": zone if isinstance(zone, str) else None,
        "total_land_ha": eff_land,
    }

    missing_evidence = [name for name in ("annual_rainfall_mm", "avg_temp_c", "soil_ph", "zone")
                        if area_conditions[name] is None]
    if water_reliability != "reliable":
        missing_evidence.append("reliable_water_supply")
    # A source/reliability answer is not a measured seasonal water quantity.
    if area_conditions["water_mm_available"] is None:
        missing_evidence.append("seasonal_water_quantity")
    assumed_inputs = []
    advisory_metadata = {
        "recommendation_level": "preliminary" if missing_evidence else "personalised",
        "setup_required": False, "missing_inputs": missing_evidence,
        "suitability_score_available": any(area_conditions[k] is not None for k in
            ("soil_ph", "annual_rainfall_mm", "water_mm_available", "avg_temp_c", "zone")),
        "input_sources": {k: "farmer_reported" for k in
                          ("district", "land_ha", "planting_month", "water_source", "water_reliability")},
        "message": ("Preliminary recommendations. " if missing_evidence else "Personalised recommendations based on supplied farm conditions. ") +
            ("Soil suitability not verified. " if area_conditions["soil_ph"] is None else "Soil pH is farmer-reported. ") +
            ("Water quantity and any missing climate conditions are not verified; missing factors are excluded from scoring."
             if missing_evidence else "Measurements are farmer-reported, not independently verified."),
    }
    advisory_metadata["input_sources"].update({k: "supplied_measurement" for k in
        ("soil_ph", "annual_rainfall_mm", "water_mm_available", "avg_temp_c", "zone")
        if area_conditions[k] is not None})
    ranking = suitability_scorer.rank_crops(area_conditions)
    d_ver = compute_data_version()
    m_ver = compute_model_version()
    g_commit = get_git_commit()
    run_id = f"RUN-{g_commit[:7]}"
    prov_meta = compute_dataset_provenance()

    if not ranking:
        return {
            **date_metadata,
            **advisory_metadata,
            "run_id": run_id,
            "data_version": d_ver,
            "model_version": m_ver,
            "model_cutoff": None,
            "data_age_days": None,
            "data_quality": "estimated",
            "is_demo": prov_meta["is_demo"],
            "data_available": True,
            "source_type": "rule_based_advisory",
            "licence": "Open Government Data Licence - Sri Lanka (DOA / CBSL / HARTI)",
            "spi_formula": "SPI = (Forecast Supply + Imports) / Projected Demand",
            "demand_basis": "District hub share of national per-capita monthly demand",
            "db_fallback": prov_meta["db_fallback"],
            "served_model": "SuitabilityScorer-with-market-gates",
            "assumptions_ref": "docs/assumptions.md",
            "farmer_id": eff_farmer_id,
            "season": eff_season,
            "message": "No suitable crops found for the given area conditions.",
            "top3": [],
        }

    all_reqs = get_crop_requirements()
    top3_results = []

    for scored_crop in ranking:
        crop_id = scored_crop.crop_id
        fit_score = scored_crop.score_0_100
        confidence_badge = "low" if missing_evidence or scored_crop.confidence == "low" else "medium"

        req = all_reqs.get(crop_id)
        if req is None:
            continue
        dur = int(math.ceil(req.duration_months))
        planting_date = pd.Timestamp(reference_date).replace(month=eff_month, day=1)
        harvest_date = planting_date + pd.DateOffset(months=dur)
        harvest_month = harvest_date.month
        # Demand context
        try:
            dem_result = demand_estimator.estimate(crop_id, harvest_month, scenario="mid")
            monthly_demand = dem_result.demand_mt
        except Exception as e:
            logger.error("Demand estimator failed for %s in month %d: %s", crop_id, eff_month, e)
            raise HTTPException(
                status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                detail=f"Demand estimation service unavailable for crop '{crop_id}': {e}",
            )

        # Check cumulative reported acreage and oversupply stop rule
        total_reported = report_store.get_total_reported_area(crop_id, eff_season, as_of=reference_date)
        yield_mid = req.yield_mid_mt_ha if req else 15.0
        loss_pct = req.loss_pct if req else 0.15

        target = target_area_calc.compute(crop_id, eff_season, monthly_demand * 4.0,
            yield_mid, loss_pct, a_reported=total_reported)
        target_ha = target.a_target_ha
        remaining_target_ha = target.a_rec_ha

        # 110% oversupply stop rule per Proposal Section 6
        is_target_full = bool(total_reported >= 1.10 * target_ha and target_ha > 0)
        target_full_warning = "TARGET FULL - DO NOT PLANT" if is_target_full else None

        if is_target_full:
            fit_score = 0.0
            rec_ha = 0.0
        else:
            rec_ha = min(round(eff_land * 0.60, 2), remaining_target_ha)

        # Map crop identifier to model identifier (e.g. chilli_green -> chilli)
        model_crop_id = "chilli" if crop_id in ("chilli", "chilli_green") else crop_id

        # Real AI 1 forecast supply & AI 2 price forecast (No 1000.0 MT or static multipliers)
        a1_forecast_supply_mt = None
        profit_range = None
        price_forecast = None
        expected_net_profit_per_acre = None
        monthly_price_ranges_12m = None

        forecast_reason = "no_forecast"
        forecast_cutoff = None
        forecast_age = None
        forecast_label = None
        projection_mode = None
        forecast_imports = 0.0
        try:
            projection = advisor_projection(model_crop_id, reference_date.isoformat(), d_ver)
            forecast_reason = projection["reason"]
            forecast_cutoff = projection.get("cutoff")
            forecast_age = projection.get("age_days")
            forecast_label = projection.get("forecast_label")
            projection_mode = projection.get("projection_mode")
            steps = projection["steps"]
            selected = next((step for step in steps if pd.Timestamp(step.row["date"]).to_period("M") == harvest_date.to_period("M")), None)
            if selected is not None:
                a1_forecast_supply_mt = float(selected.supply.point_forecast)
                forecast_imports = float(selected.row.get("import_volume_mt", 0.0))
                price = selected.price
                p10, p50, p90 = price.lower_bound, price.best_forecast, price.upper_bound
                price_forecast = {"p10_rs_kg": p10, "p50_rs_kg": p50, "p90_rs_kg": p90,
                    "target_month": harvest_date.strftime("%Y-%m"), "interval_kind": "scenario_bounds",
                    "coverage_guaranteed": False, "served_model": price.served_model,
                    "retail_p10_rs_kg": price.retail_band_low,
                    "retail_p50_rs_kg": price.modeled_retail_price,
                    "retail_p90_rs_kg": price.retail_band_high,
                    "forecast_label": forecast_label}
                profit_range = {"p10_rs_kg": p10, "p90_rs_kg": p90}
                expected_net_profit_per_acre = {
                    "p10_rs_per_acre": round((req.yield_low_mt_ha * 1000 * (1-loss_pct) * p10 - req.cost_per_ha_rs) * 0.404686, 1),
                    "p90_rs_per_acre": round((req.yield_high_mt_ha * 1000 * (1-loss_pct) * p90 - req.cost_per_ha_rs) * 0.404686, 1),
                    "basis": "wholesale_revenue_less_catalog_costs; farmgate_margin_not_available",
                    "interval_kind": "scenario_bounds",
                }
                monthly_price_ranges_12m = [{"month": i + 1, "target_month": str(step.row["year_month"]),
                    "p10_rs_kg": step.price.lower_bound, "p50_rs_kg": step.price.best_forecast,
                    "p90_rs_kg": step.price.upper_bound, "interval_kind": "scenario_bounds",
                    "retail_p10_rs_kg": step.price.retail_band_low,
                    "retail_p50_rs_kg": step.price.modeled_retail_price,
                    "retail_p90_rs_kg": step.price.retail_band_high,
                    "forecast_mode": projection_mode,
                    "forecast_label": forecast_label,
                    "coverage_guaranteed": False} for i, step in enumerate(
                        [x for x in steps if pd.Timestamp(x.row["date"]) >= planting_date][:12])]
                forecast_reason = None
            elif not forecast_reason:
                forecast_reason = "harvest_date_outside_projection"
        except (ValueError, RuntimeError, KeyError, TypeError) as err:
            forecast_reason = "forecast_unavailable"
            logger.warning("Forecast unavailable for %s: %s", crop_id, err)

        planting_window = (
            f"Month {req.plant_start_month}–{req.plant_end_month}" if req else f"Month {eff_month}"
        )
        harvest_period = f"{harvest_date:%Y-%m} (approx)"

        if a1_forecast_supply_mt is not None:
            spi_res = spi_engine.compute_spi(
                crop=model_crop_id,
                forecast_supply_mt=a1_forecast_supply_mt,
                month=harvest_month,
                target_date=harvest_date.strftime("%Y-%m"),
                import_volume_mt=forecast_imports,
                loss_pct=loss_pct,
            )
            spi_band = spi_res.spi_label
            spi_ratio = spi_res.spi_ratio
            supply_quality = "conditional_projection"
        else:
            spi_band = "Unknown"
            spi_ratio = None
            supply_quality = "no_supply_data"

        exp_yield = round(rec_ha * yield_mid, 2)
        floor_price = settings.crops[model_crop_id].min_fair_farmgate_price if model_crop_id in settings.crops else None
        cost_ha = req.cost_per_ha_rs if req else None
        cost_acre = round(cost_ha * 0.404686) if cost_ha is not None else None

        top3_results.append({
            "rank": len(top3_results) + 1,
            "crop_id": crop_id,
            "crop_name": scored_crop.crop_name,
            "crop_name_si": req.crop_name_si if req else scored_crop.crop_name,
            "crop_name_ta": _CROP_TAMIL_NAMES.get(crop_id, scored_crop.crop_name),
            "fit_score": fit_score,
            "confidence_badge": "low" if forecast_reason else confidence_badge,
            "assumed_inputs": assumed_inputs,
            **advisory_metadata,
            "forecast_unavailable_reason": forecast_reason,
            "model_cutoff": forecast_cutoff,
            "data_age_days": forecast_age,
            "forecast_assumptions": ([forecast_label] if forecast_label else []) +
                ["Future weather, planting, yield and imports use persistence scenarios", "Demand and costs use catalog estimates"],
            "forecast_label": forecast_label,
            "projection_mode": projection_mode,
            "demand_data_quality": "estimated",
            "demand_source": dem_result.source_note,
            "suitability_reasons": scored_crop.reasons,
            "planting_window_fits": scored_crop.planting_window_fits,
            "supply_forecast_mt": a1_forecast_supply_mt,
            "supply_data_quality": supply_quality,
            "profit_range_rs_kg": profit_range,
            "price_forecast": price_forecast,
            "price_data_quality": "conditional_projection" if price_forecast is not None else "no_price_data",
            "fair_floor_price_rs_kg": floor_price,
            "expected_net_profit_per_acre": expected_net_profit_per_acre,
            "monthly_price_ranges_12m": monthly_price_ranges_12m,
            "risk_level": "High" if is_target_full or spi_band == "Glut" or not scored_crop.planting_window_fits else "Unknown" if forecast_reason else "Medium",
            "water_need_mm_season": req.water_mm_season if req else None,
            "planting_window": planting_window,
            "harvest_period": harvest_period,
            "duration_months": dur,
            "spi_band_at_harvest": spi_band,
            "spi_ratio_at_harvest": spi_ratio,
            "growing_duration_days": (req.duration_months * 30) if req else 90,
            "cost_per_ha_rs": cost_ha,
            "estimated_cost_per_acre_rs": cost_acre,
            "source_note": req.source_note if req else "Department of Agriculture / CBSL / HARTI",
            "licence": "Open Government Data Licence - Sri Lanka (DOA / CBSL / HARTI)",
            "spi_formula": "SPI = (Forecast Supply + Imports) / Projected Demand",
            "demand_basis": "District hub share of national per-capita monthly demand",
            "primary_fertilizer": None,
            "soil_requirement": f"pH {req.soil_ph_min}?{req.soil_ph_max} (catalog range)",
            "allocated_ha": rec_ha,
            "allocated_area_ha": rec_ha,
            "recommended_ha": rec_ha,
            "expected_yield_mt": exp_yield,
            "expected_yield_mt_ha": yield_mid,
            "target_area_ha": target_ha,
            "cumulative_reported_ha": total_reported,
            "remaining_target_ha": remaining_target_ha,
            "is_target_full": is_target_full,
            "stop_rule_triggered": is_target_full,
            "status": "PAUSED" if is_target_full or remaining_target_ha <= 0 or spi_band == "Glut" or not scored_crop.planting_window_fits or fit_score < 60 else "ADVISORY",
            "target_full_warning": target_full_warning,
            "data_available": True,
            "is_demo": bool(settings.allow_stale_forecasts or prov_meta["is_demo"]),
            "source_type": "rule_based_advisory",
        })

    # Rank all candidates before selection. No simultaneous allocation may exceed farm land.
    top3_results.sort(key=lambda c: (
        c["status"] != "PAUSED",
        c["forecast_unavailable_reason"] is None,
        c["fit_score"],
        (c["expected_net_profit_per_acre"] or {}).get("p10_rs_per_acre", float("-inf")),
    ), reverse=True)
    top3_results = top3_results[:3]
    land_remaining = eff_land
    for index, item in enumerate(top3_results):
        area = 0.0 if item["status"] == "PAUSED" else min(item["recommended_ha"], land_remaining)
        area = math.floor(max(0.0, area) * 100) / 100
        land_remaining = max(0.0, land_remaining - area)
        item.update(rank=index + 1, recommended_ha=area, allocated_ha=area, allocated_area_ha=area,
                    expected_yield_mt=round(area * item["expected_yield_mt_ha"], 2))
        profit = item["expected_net_profit_per_acre"]
        if profit:
            profit["p10_total_profit_lkr"] = round(profit["p10_rs_per_acre"] * area / 0.404686, 1)
            profit["p90_total_profit_lkr"] = round(profit["p90_rs_per_acre"] * area / 0.404686, 1)
    cutoffs = [item["model_cutoff"] for item in top3_results if item["model_cutoff"]]
    ages = [item["data_age_days"] for item in top3_results if item["data_age_days"] is not None]
    model_cutoff = min(cutoffs) if cutoffs else None
    data_age_days = max(ages) if ages else None

    return {
        **date_metadata,
        **advisory_metadata,
        "run_id": f"RUN-{g_commit[:7]}",
        "data_version": d_ver,
        "model_version": m_ver,
        "model_cutoff": model_cutoff,
        "data_age_days": data_age_days,
        "data_quality": "estimated",
        "is_demo": bool(settings.allow_stale_forecasts or prov_meta["is_demo"]),
        "demonstration_mode": settings.allow_stale_forecasts,
        "data_available": True,
        "source_type": "rule_based_advisory",
        "licence": "Open Government Data Licence - Sri Lanka (DOA / CBSL / HARTI)",
        "spi_formula": "SPI = (Forecast Supply + Imports) / Projected Demand",
        "demand_basis": "District hub share of national per-capita monthly demand",
        "db_fallback": prov_meta["db_fallback"],
        "served_model": "SuitabilityScorer-with-market-gates",
        "assumptions_ref": "docs/assumptions.md",
        "farmer_id": eff_farmer_id,
        "season": eff_season,
        "district": eff_district,
        "total_land_ha": eff_land,
        "top3": top3_results,
    }


@router.get("/api/farmer/reports")
def get_farmer_history(
    farmer_id: Optional[str] = Query(None),
    db: Session = Depends(get_db),
    current_user: Any = Depends(require_farmer),
):
    """
    Retrieve all planting and harvest reports submitted under a farmer's pseudonymous ID.
    Enforces privacy by disallowing names, phones, or NICs.
    """
    eff_fid = farmer_id
    if not eff_fid:
        eff_fid = getattr(current_user, "pseudonymous_id", None) or (
            current_user.get("pseudonymous_id") if isinstance(current_user, dict) else None
        )
    if not eff_fid:
        raise HTTPException(status_code=400, detail="farmer_id is required")

    plantings = (
        db.query(PlantingReportModel)
        .filter(PlantingReportModel.pseudonymous_id == eff_fid)
        .order_by(PlantingReportModel.submitted_at.desc())
        .all()
    )
    harvests = (
        db.query(HarvestReportModel)
        .join(PlantingReportModel, HarvestReportModel.planting_report_id == PlantingReportModel.report_id)
        .filter(PlantingReportModel.pseudonymous_id == eff_fid)
        .order_by(HarvestReportModel.submitted_at.desc())
        .all()
    )

    return {
        "farmer_id": eff_fid,
        "planting_reports": [p.to_dict() for p in plantings],
        "harvest_reports": [h.to_dict() for h in harvests],
    }


@router.get("/api/farmer/profile")
def get_farmer_profile(
    farmer_id: Optional[str] = Query(None),
    db: Session = Depends(get_db),
    current_user: Any = Depends(require_farmer),
):
    """Retrieve a farmer's persisted pseudonymous profile instead of static client defaults."""
    eff_fid = farmer_id or getattr(current_user, "pseudonymous_id", None) or (
        current_user.get("pseudonymous_id") if isinstance(current_user, dict) else None
    )
    if not eff_fid:
        raise HTTPException(status_code=400, detail="farmer_id is required")
    profile = (
        db.query(FarmerProfileModel)
        .filter(FarmerProfileModel.pseudonymous_id == eff_fid)
        .first()
    )
    if profile is None:
        raise HTTPException(status_code=404, detail="Farmer profile not found")
    return {"status": "OK", "profile": profile.to_dict()}


@router.post("/api/farmer/profile")
def upsert_farmer_profile(
    payload: FarmerProfileCreateOrUpdate,
    db: Session = Depends(get_db),
    current_user: Any = Depends(require_farmer),
):
    """
    Create or update a pseudonymous farmer profile.
    Strictly forbids storing name, NIC, phone, or GPS coordinates.
    """
    if payload.conditions_confirmed and not all((payload.water_source, payload.water_reliability, payload.planting_month)):
        raise HTTPException(status_code=422, detail="Confirmed farm setup requires water source, reliability and planting month")
    existing = (
        db.query(FarmerProfileModel)
        .filter(FarmerProfileModel.pseudonymous_id == payload.pseudonymous_id)
        .first()
    )
    now = datetime.now(timezone.utc)
    district_row = db.query(DistrictModel).filter(
        func.lower(DistrictModel.name) == payload.district.strip().lower()
    ).first()
    if district_row is None:
        raise HTTPException(status_code=422, detail="Choose a supported district; location cannot be assumed")
    dist_id = district_row.district_id
    div_id = resolve_division_id(db, dist_id, payload.divisional_secretariat)
    irr_code = normalize_irrigation_code(payload.irrigation_type, payload.irrigation_subtype)
    if payload.water_source:
        irr_code = {"rainfall": "rainfed", "well": "agro_well"}.get(payload.water_source, "irrigated")
    soil_code = normalize_soil_code(payload.soil_type)
    lang_code = normalize_lang_code(payload.language)
    farm_conditions = {"water_source": payload.water_source,
                       "water_reliability": payload.water_reliability,
                       "planting_month": payload.planting_month,
                       "conditions_confirmed": payload.conditions_confirmed}

    if existing:
        existing.district_id = dist_id
        existing.division_id = div_id
        existing.total_land_ha = payload.total_land_ha
        existing.irrigation_code = irr_code
        existing.soil_code = soil_code
        existing.soil_ph = payload.soil_ph
        existing.farm_conditions = farm_conditions
        existing.lang_code = lang_code
        existing.consent_given = payload.consent_given
        db.commit()
        return {"status": "UPDATED", "profile": existing.to_dict()}
    else:
        profile = FarmerProfileModel(
            pseudonymous_id=payload.pseudonymous_id,
            district_id=dist_id,
            division_id=div_id,
            total_land_ha=payload.total_land_ha,
            irrigation_code=irr_code,
            soil_code=soil_code,
            soil_ph=payload.soil_ph,
            farm_conditions=farm_conditions,
            consent_given=payload.consent_given,
            consent_at=now,
            lang_code=lang_code,
            created_at=now,
            updated_at=now,
        )
        db.add(profile)
        db.commit()
        return {"status": "CREATED", "profile": profile.to_dict()}


# Backwards compatibility aliases
create_or_update_farmer_profile = upsert_farmer_profile
farmer_top3 = farmer_top3_recommendations


@router.post("/api/farmer/report")
def submit_farmer_planting_report(
    payload: Dict[str, Any] = Body(...),
    db: Session = Depends(get_db),
):
    """Convenience endpoint for farmers to submit seasonal planting reports."""
    from govisense.api.main import submit_planting_report
    return submit_planting_report(payload, db=db)

