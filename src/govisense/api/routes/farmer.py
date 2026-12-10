"""
Farmer Advisor & Mobile Application Router
Team DARKBITE · ModelX 2.0 Proposal Specification
Provides Crop Suitability Scorer Top 3 recommendations, 110% oversupply stop rule,
12-month expected price bands (P10-P90), and pseudonymous farmer profile management.
"""

from __future__ import annotations

import logging
from datetime import date, datetime, timezone
from typing import Optional, Dict, Any

from fastapi import APIRouter, Body, Depends, HTTPException, Query, status
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session

from govisense.api.deps import get_db, require_farmer, get_optional_current_user
from govisense.config import settings
from govisense.db.lookups import (
    normalize_irrigation_code,
    normalize_lang_code,
    normalize_soil_code,
    resolve_district_id,
    resolve_division_id,
)
from govisense.db.session import get_session
from govisense.db.models import (
    FarmerProfileModel,
    PlantingReportModel,
    HarvestReportModel,
)
from govisense.feedback.planting_reports import PlantingReportStore
from govisense.models.suitability_scorer import SuitabilityScorer
from govisense.models.demand_estimator import DemandEstimator
from govisense.models.a3_supply_pressure import SupplyPressureEngine
from govisense.models.target_area import TargetAreaCalculator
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
    district: str = "Anuradhapura"
    divisional_secretariat: Optional[str] = None
    total_land_ha: float = Field(..., gt=0.0, le=100.0)
    irrigation_type: str = "irrigated"
    irrigation_subtype: Optional[str] = None
    soil_type: Optional[str] = None
    soil_ph: Optional[float] = None
    consent_given: bool = True
    language: str = "si"


@router.get("/api/farmer/top3", dependencies=[Depends(require_farmer)])
def farmer_top3_recommendations(
    farmer_id: Optional[str] = Query(None),
    soil_ph: Optional[float] = Query(None),
    soil_type: Optional[str] = Query(None),
    irrigation_type: Optional[str] = Query(None),
    irrigation_subtype: Optional[str] = Query(None),
    district: Optional[str] = Query(None),
    divisional_secretariat: Optional[str] = Query(None),
    land_area_ha: Optional[float] = Query(None),
    land_ha: Optional[float] = Query(None),
    season: Optional[str] = Query(None),
    planting_month: Optional[int] = Query(None, ge=1, le=12),
    current_month: Optional[int] = Query(None, ge=1, le=12),
    is_rainfed: Optional[bool] = Query(None),
    annual_rainfall_mm: Optional[float] = Query(None),
    avg_temp_c: Optional[float] = Query(None),
    zone: Optional[str] = Query(None),
    water_source: Optional[str] = Query(None),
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

    if not isinstance(db, Session):
        db = get_session()

    eff_district = district if isinstance(district, str) else "Anuradhapura"
    eff_irrigation = irrigation_type if isinstance(irrigation_type, str) else "irrigated"
    eff_season = season if isinstance(season, str) else "Maha 2025/2026"
    user_pid = getattr(current_user, "pseudonymous_id", None) or (
        current_user.get("pseudonymous_id") if isinstance(current_user, dict) else None
    )
    eff_farmer_id = farmer_id if isinstance(farmer_id, str) else (user_pid or "LK-AP-DEFAULT")
    eff_land = land_ha if isinstance(land_ha, (int, float)) else (land_area_ha if isinstance(land_area_ha, (int, float)) else 1.0)
    eff_rainfed = is_rainfed if isinstance(is_rainfed, bool) else (eff_irrigation.lower() == "rainfed")

    area_conditions = {
        "farmer_id": eff_farmer_id,
        "district": eff_district,
        "divisional_secretariat": divisional_secretariat if isinstance(divisional_secretariat, str) else "Nuwaragam Palatha Central",
        "soil_ph": soil_ph if isinstance(soil_ph, (int, float)) else 6.5,
        "soil_type": soil_type if isinstance(soil_type, str) else "Reddish Brown Earth (RBE)",
        "irrigation_type": eff_irrigation,
        "irrigation_subtype": irrigation_subtype if isinstance(irrigation_subtype, str) else "major_irrigation",
        "is_rainfed": eff_rainfed,
        "current_month": eff_month,
        "planting_month": eff_month,
        "season": eff_season,
        "annual_rainfall_mm": annual_rainfall_mm if isinstance(annual_rainfall_mm, (int, float)) else 1100.0,
        "avg_temp_c": avg_temp_c if isinstance(avg_temp_c, (int, float)) else 28.0,
        "zone": zone if isinstance(zone, str) else "dry",
        "total_land_ha": eff_land,
    }

    ranking = suitability_scorer.rank_crops(area_conditions)
    d_ver = compute_data_version()
    m_ver = compute_model_version()
    g_commit = get_git_commit()
    run_id = f"RUN-{g_commit[:7]}"
    prov_meta = compute_dataset_provenance()

    if not ranking:
        return {
            **date_metadata,
            "run_id": run_id,
            "data_version": d_ver,
            "model_version": m_ver,
            "model_cutoff": None,
            "data_age_days": None,
            "data_quality": prov_meta["data_quality"],
            "is_demo": prov_meta["is_demo"],
            "data_available": True,
            "source_type": "empirical_recommendation",
            "licence": "Open Government Data Licence - Sri Lanka (DOA / CBSL / HARTI)",
            "spi_formula": "SPI = (Forecast Supply + Imports) / Projected Demand",
            "demand_basis": "District hub share of national per-capita monthly demand",
            "db_fallback": prov_meta["db_fallback"],
            "served_model": "SuitabilityScorer-v1.4",
            "assumptions_ref": "docs/assumptions.md",
            "farmer_id": eff_farmer_id,
            "season": eff_season,
            "message": "No suitable crops found for the given area conditions.",
            "top3": [],
        }

    all_reqs = get_crop_requirements()
    top3_results = []

    for scored_crop in ranking[:3]:
        crop_id = scored_crop.crop_id
        fit_score = scored_crop.score_0_100
        confidence_badge = scored_crop.confidence

        req = all_reqs.get(crop_id)
        # Demand context
        try:
            dem_result = demand_estimator.estimate(crop_id, eff_month, scenario="mid")
            monthly_demand = dem_result.demand_mt
        except Exception as e:
            logger.error("Demand estimator failed for %s in month %d: %s", crop_id, eff_month, e)
            raise HTTPException(
                status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                detail=f"Demand estimation service unavailable for crop '{crop_id}': {e}",
            )

        # Check cumulative reported acreage and oversupply stop rule
        total_reported = report_store.get_total_reported_area(crop_id, eff_season)
        yield_mid = req.yield_mid_mt_ha if req else 15.0
        loss_pct = req.loss_pct if req else 0.15

        target_ha = round((monthly_demand * 4.0) / (yield_mid * (1.0 - loss_pct) * 1.05), 1)
        remaining_target_ha = max(0.0, round(target_ha - total_reported, 1))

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

        try:
            import govisense.api.main as api_main
            api_main._ensure_models_loaded()
            cached_df = api_main.cached_df
            if cached_df is not None and model_crop_id in api_main.a1_models:
                crop_df = cached_df[cached_df["crop"] == model_crop_id].sort_values("date")
                if not crop_df.empty:
                    latest_row = crop_df.iloc[-1]
                    a1_res = api_main.a1_models[model_crop_id].predict_row(latest_row)
                    a1_forecast_supply_mt = float(a1_res.point_forecast)

            if cached_df is not None and model_crop_id in api_main.a2_models:
                crop_df = cached_df[cached_df["crop"] == model_crop_id].sort_values("date")
                if not crop_df.empty:
                    latest_row = crop_df.iloc[-1]
                    a2_res = api_main.a2_models[model_crop_id].forecast_step(latest_row, horizon=1)
                    p10 = round(float(a2_res.lower_bound), 1)
                    p50 = round(float(a2_res.best_forecast), 1)
                    p90 = round(float(a2_res.upper_bound), 1)
                    profit_range = {"p10_rs_kg": p10, "p90_rs_kg": p90}
                    price_forecast = {"p10_rs_kg": p10, "p50_rs_kg": p50, "p90_rs_kg": p90}

                    # Conformal multi-month price intervals (horizons 1..12) directly from A2 model
                    monthly_price_ranges_12m = []
                    for m in range(1, 13):
                        step_res = api_main.a2_models[model_crop_id].forecast_step(latest_row, horizon=m)
                        monthly_price_ranges_12m.append({
                            "month": m,
                            "p10_rs_kg": round(float(step_res.lower_bound), 1),
                            "p50_rs_kg": round(float(step_res.best_forecast), 1),
                            "p90_rs_kg": round(float(step_res.upper_bound), 1),
                        })

                    yield_kg_acre = yield_mid * 0.4047 * 1000.0
                    cost_acre = (req.cost_per_ha_rs if req else 150000.0) * 0.4047
                    yield_low_kg_ha = (req.yield_low_mt_ha if req else yield_mid * 0.8) * 1000.0
                    yield_high_kg_ha = (req.yield_high_mt_ha if req else yield_mid * 1.2) * 1000.0
                    cost_ha = (req.cost_per_ha_rs if req else 150000.0)
                    expected_net_profit_per_acre = {
                        "p10_rs_per_acre": round(yield_kg_acre * p10 - cost_acre, 1),
                        "p90_rs_per_acre": round(yield_kg_acre * p90 - cost_acre, 1),
                        "p10_total_profit_lkr": round(((yield_low_kg_ha * p10) - cost_ha) * rec_ha, 1),
                        "p90_total_profit_lkr": round(((yield_high_kg_ha * p90) - cost_ha) * rec_ha, 1),
                    }
        except Exception as err:
            logger.warning("Failed to evaluate A1/A2 models for %s: %s", crop_id, err)

        dur = req.duration_months if req else 3
        harvest_month = ((eff_month + dur - 1) % 12) + 1
        planting_window = (
            f"Month {req.plant_start_month}–{req.plant_end_month}" if req else f"Month {eff_month}"
        )
        harvest_period = f"Month {harvest_month} (approx)"

        if a1_forecast_supply_mt is not None:
            spi_res = spi_engine.compute_spi(
                crop=model_crop_id,
                forecast_supply_mt=a1_forecast_supply_mt,
                month=harvest_month,
                target_date=f"Month {harvest_month}",
            )
            spi_band = spi_res.spi_label
            spi_ratio = spi_res.spi_ratio
            supply_quality = "real"
        else:
            spi_band = "Unknown"
            spi_ratio = None
            supply_quality = "no_supply_data"

        exp_yield = round(rec_ha * yield_mid, 2)
        floor_price = settings.crops[crop_id].min_fair_farmgate_price if crop_id in settings.crops else 120.0
        cost_ha = req.cost_per_ha_rs if req else None
        cost_acre = round(cost_ha * 0.404686) if cost_ha is not None else None

        top3_results.append({
            "rank": len(top3_results) + 1,
            "crop_id": crop_id,
            "crop_name": scored_crop.crop_name,
            "crop_name_si": req.crop_name_si if req else scored_crop.crop_name,
            "crop_name_ta": _CROP_TAMIL_NAMES.get(crop_id, scored_crop.crop_name),
            "fit_score": fit_score,
            "confidence_badge": confidence_badge,
            "suitability_reasons": scored_crop.reasons,
            "supply_forecast_mt": a1_forecast_supply_mt,
            "supply_data_quality": supply_quality,
            "profit_range_rs_kg": profit_range,
            "price_forecast": price_forecast,
            "price_data_quality": "real" if price_forecast is not None else "no_price_data",
            "fair_floor_price_rs_kg": floor_price,
            "expected_net_profit_per_acre": expected_net_profit_per_acre,
            "monthly_price_ranges_12m": monthly_price_ranges_12m,
            "risk_level": "Low" if fit_score >= 70 else "Medium",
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
            "primary_fertilizer": "NPK + Compost",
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
            "status": "PAUSED" if is_target_full else "APPROVED",
            "target_full_warning": target_full_warning,
            "data_available": True,
            "is_demo": False,
            "source_type": "empirical_recommendation",
        })

    d_ver = compute_data_version()
    m_ver = compute_model_version()
    g_commit = get_git_commit()
    prov_meta = compute_dataset_provenance()
    model_cutoff = None
    data_age_days = None
    try:
        import govisense.api.main as api_main
        cdf = getattr(api_main, "cached_df", None)
        if cdf is not None and "date" in cdf.columns and len(cdf) > 0:
            max_dt = cdf["date"].max()
            model_cutoff = str(max_dt)[:10]
            data_age_days = max(0, (datetime.now() - datetime.fromisoformat(model_cutoff)).days)
    except Exception:
        pass

    return {
        **date_metadata,
        "run_id": f"RUN-{g_commit[:7]}",
        "data_version": d_ver,
        "model_version": m_ver,
        "model_cutoff": model_cutoff,
        "data_age_days": data_age_days,
        "data_quality": prov_meta["data_quality"],
        "is_demo": prov_meta["is_demo"],
        "data_available": True,
        "source_type": "empirical_recommendation",
        "licence": "Open Government Data Licence - Sri Lanka (DOA / CBSL / HARTI)",
        "spi_formula": "SPI = (Forecast Supply + Imports) / Projected Demand",
        "demand_basis": "District hub share of national per-capita monthly demand",
        "db_fallback": prov_meta["db_fallback"],
        "served_model": "SuitabilityScorer-v1.4",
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
    existing = (
        db.query(FarmerProfileModel)
        .filter(FarmerProfileModel.pseudonymous_id == payload.pseudonymous_id)
        .first()
    )
    now = datetime.now(timezone.utc)
    dist_id = resolve_district_id(db, payload.district)
    div_id = resolve_division_id(db, dist_id, payload.divisional_secretariat)
    irr_code = normalize_irrigation_code(payload.irrigation_type, payload.irrigation_subtype)
    soil_code = normalize_soil_code(payload.soil_type)
    lang_code = normalize_lang_code(payload.language)

    if existing:
        existing.district_id = dist_id
        existing.division_id = div_id
        existing.total_land_ha = payload.total_land_ha
        existing.irrigation_code = irr_code
        existing.soil_code = soil_code
        existing.soil_ph = payload.soil_ph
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

