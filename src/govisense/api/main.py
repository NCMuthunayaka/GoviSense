"""
GoviSense FastAPI Backend Server
Provides REST endpoints for AI 1 (Harvest Forecast), AI 2 (Price Forecast),
AI 3 (Supply Pressure Index), and AI 4 (Gap-Filling Optimization).
Also provides WP2 endpoints: /api/farmer/top3 (farmer crop recommendation).
"""

import os

# Containers report the host's core count, so OpenMP/BLAS (LightGBM, numpy,
# statsmodels) spawn dozens of threads on a fraction of a CPU and training
# crawls (40+ minutes on Railway). Must be set before those libraries load.
for _var in ("OMP_NUM_THREADS", "OPENBLAS_NUM_THREADS", "MKL_NUM_THREADS", "NUMEXPR_NUM_THREADS"):
    os.environ.setdefault(_var, "1")

from contextlib import asynccontextmanager
import logging
import threading
import time

from fastapi import FastAPI, Query, HTTPException, Depends, status, Request
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse
from pydantic import BaseModel, Field
from typing import List, Optional, Dict, Any
from datetime import datetime, timezone
import uuid
import pandas as pd
import numpy as np
import math

from govisense.config import settings, HUB_SHARE
from govisense.data.clean import load_monthly_dataset, engineer_features
from govisense.models.a1_allocation import HarvestVolumeForecaster
from govisense.models.a2_price_forecast import PriceForecaster, compute_modeled_retail_price
from govisense.models.a3_supply_pressure import SupplyPressureEngine, SPIResult
from govisense.models.a4_gap_deadline import GapFillingOptimizer, FarmerAllocationOptimizer
from govisense.models.demand_estimator import DemandEstimator
from govisense.models.suitability_scorer import SuitabilityScorer
from govisense.models.target_area import TargetAreaCalculator
from govisense.feedback.planting_reports import PlantingReportStore, PlantingReport
from govisense.db.history import DecisionHistoryStore, DecisionRecord, evaluate_confidence_badge
from govisense.db import (
    init_db,
    get_session,
    get_active_dialect,
    FarmerProfileModel,
    OfficerModel,
    UserModel,
    PipelineRunModel,
    DecisionRecordModel,
    PlantingReportModel,
    HarvestReportModel,
    ForecastSnapshotModel,
    DataCatalogueModel,
    MonthlyDataModel,
    AlertModel,
    AlertStatusModel,
    EvaluationResultModel,
)
from govisense.db.lookups import (
    ensure_crop_exists,
    ensure_farmer_profile,
    normalize_irrigation_code,
    normalize_lang_code,
    normalize_sale_channel,
    normalize_soil_code,
    resolve_designation_id,
    resolve_district_id,
    resolve_division_id,
    resolve_season_id,
)
from govisense.db.models import (
    CropModel,
    DistrictModel,
    HarvestReportProblemModel,
    MarketPriceRecord,
    SeasonModel,
)
from govisense.db.session import get_db_session
from govisense.api.auth import (
    router as jwt_auth_router,
    require_officer,
    require_admin,
)
from govisense.api.schemas import MarketPricesResponse, MarketPriceItemResponse
from govisense.simulation.agent_sim import MarketAdoptionSimulator, calculate_interval_coverage
from govisense.provenance import compute_data_version, compute_model_version, get_git_commit, compute_dataset_provenance
from govisense.evaluation.backtest import run_walk_forward_evaluation

# Import modular routers
from govisense.api.routes.auth import (
    router as auth_router,
    ensure_seed_users,
    login_user,
    LoginPayload,
)
from govisense.api.routes.alerts import (
    router as alerts_router,
    list_alerts,
    acknowledge_alert,
    AlertAckPayload,
    OfficerNoteRequest,
    AskOfficerRequest,
)
from govisense.api.routes.feedback import (
    router as feedback_router,
    list_ground_reports,
    submit_planting_report,
    submit_harvest_report,
    get_planting_reports,
    retrigger_pipeline,
)
from govisense.api.routes.data import (
    router as data_router,
    list_data_catalogue,
    get_sources_summary,
    get_adoption_summary,
    get_latest_prices,
    get_evaluation_scoreboard,
)
from govisense.api.routes.officer import (
    router as officer_router,
    simulate_scenario,
    SimulationRequest,
    list_pipeline_runs,
    get_pipeline_run_detail,
    save_decision_action,
    get_officer_decision_history,
)
from govisense.api.routes.farmer import (
    router as farmer_router,
    farmer_top3_recommendations,
    create_or_update_farmer_profile,
    get_farmer_history,
)
from govisense.api.routes.pipeline import router as pipeline_router

# Configure structured logging
logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
)
logger = logging.getLogger("govisense.api")


# Global in-memory cache for models and data
cached_df: Optional[pd.DataFrame] = None
spi_engine = SupplyPressureEngine()
optimizer = GapFillingOptimizer()
farmer_optimizer = FarmerAllocationOptimizer()
demand_estimator = DemandEstimator()
suitability_scorer = SuitabilityScorer()
target_area_calc = TargetAreaCalculator()
report_store = PlantingReportStore()
history_store = DecisionHistoryStore()
adoption_sim = MarketAdoptionSimulator()
a1_models: Dict[str, HarvestVolumeForecaster] = {}
a2_models: Dict[str, PriceForecaster] = {}


_train_lock = threading.Lock()


def _ensure_models_loaded():
    if cached_df is None or len(a1_models) < 2 or len(a2_models) < 2:
        load_and_train()


def load_and_train(init_database: bool = True):
    """Train A1/A2 models. Thread-safe: concurrent callers wait for one run."""
    global cached_df
    with _train_lock:
        if init_database:
            try:
                init_db()
            except Exception as e:
                logger.warning(f"Database initialization failed: {e}")

        started = time.monotonic()
        df = engineer_features(load_monthly_dataset())
        new_a1: Dict[str, HarvestVolumeForecaster] = {}
        new_a2: Dict[str, PriceForecaster] = {}
        for crop in ["big_onion", "chilli"]:
            # AI 1
            a1 = HarvestVolumeForecaster(crop=crop)
            cutoff = df["date"].max() - pd.DateOffset(months=6)
            a1.train(df[df["date"] <= cutoff])
            a1.evaluate_test_set(df[df["date"] > cutoff])
            new_a1[crop] = a1

            # AI 2
            cutoff = df["date"].max() - pd.DateOffset(months=6)
            a2 = PriceForecaster(crop=crop)
            a2.train_and_select(df[df["date"] <= cutoff], df[df["date"] > cutoff])
            new_a2[crop] = a2

        # Publish only complete results; update in place so references stay valid.
        cached_df = df
        a1_models.update(new_a1)
        a2_models.update(new_a2)
        logger.info("Models trained in %.1fs", time.monotonic() - started)


def _startup_tasks() -> None:
    """DB setup, seeding and model training, run off the request path."""
    try:
        init_db()
    except Exception as e:
        logger.warning(f"Database initialization failed: {e}")
    try:
        ensure_seed_users()
    except Exception as e:
        logger.warning(f"Failed to seed users during startup: {e}")
    try:
        from govisense.api.routes.alerts import seed_alerts_from_templates
        seed_alerts_from_templates()
    except Exception as e:
        logger.warning(f"Failed to seed alert templates during startup: {e}")
    try:
        load_and_train(init_database=False)
    except Exception:
        logger.exception("Background model training failed")


@asynccontextmanager
async def lifespan(app: FastAPI):
    """Start serving immediately; DB seeding and model training run in the
    background so auth endpoints are reachable right after a deploy."""
    threading.Thread(target=_startup_tasks, name="govisense-startup", daemon=True).start()
    yield


app = FastAPI(
    title="GoviSense API",
    description="Agricultural Supply Pressure & Price Forecasting System for Sri Lanka",
    version="1.0.0",
    lifespan=lifespan,
)

# Configured CORS: explicit allowed origins, no wildcard credential security risk
app.add_middleware(
    CORSMiddleware,
    allow_origins=settings.cors_origins,
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)

_SERVER_STARTED_AT = time.monotonic()
_MAX_REQUEST_BYTES = int(os.getenv("MAX_REQUEST_BYTES", str(2 * 1024 * 1024)))  # 2 MB
_MONITORING_LOCK = threading.Lock()
_MONITORING_METRICS: Dict[str, Any] = {
    "total_requests": 0,
    "error_4xx": 0,
    "error_5xx": 0,
    "latency_ms_sum": 0.0,
    "latency_ms_max": 0.0,
}


@app.middleware("http")
async def security_and_monitoring_middleware(request: Request, call_next):
    content_length = request.headers.get("content-length")
    if content_length and content_length.isdigit() and int(content_length) > _MAX_REQUEST_BYTES:
        return JSONResponse(
            status_code=413,
            content={"detail": f"Request payload exceeds maximum limit ({_MAX_REQUEST_BYTES} bytes)."},
        )

    started = time.perf_counter()
    try:
        response = await call_next(request)
    except Exception:
        with _MONITORING_LOCK:
            _MONITORING_METRICS["total_requests"] += 1
            _MONITORING_METRICS["error_5xx"] += 1
        raise

    elapsed_ms = round((time.perf_counter() - started) * 1000.0, 2)
    with _MONITORING_LOCK:
        _MONITORING_METRICS["total_requests"] += 1
        _MONITORING_METRICS["latency_ms_sum"] += elapsed_ms
        if elapsed_ms > _MONITORING_METRICS["latency_ms_max"]:
            _MONITORING_METRICS["latency_ms_max"] = elapsed_ms
        if 400 <= response.status_code < 500:
            _MONITORING_METRICS["error_4xx"] += 1
        elif response.status_code >= 500:
            _MONITORING_METRICS["error_5xx"] += 1

    response.headers.setdefault("X-Content-Type-Options", "nosniff")
    response.headers.setdefault("X-Frame-Options", "DENY")
    response.headers.setdefault("Referrer-Policy", "no-referrer")
    if request.url.path.startswith("/api/auth/"):
        response.headers.setdefault("Cache-Control", "no-store")
    return response


class ClientTelemetryPayload(BaseModel):
    event_type: str = Field(..., max_length=48)
    severity: str = Field(default="info", max_length=16)
    source: str = Field(default="mobile", max_length=48)
    message: str = Field(..., max_length=1000)
    details: Optional[Dict[str, Any]] = None
    consent_given: bool = True


class UserSurveyPayload(BaseModel):
    rating: int = Field(..., ge=1, le=5)
    category: str = Field(default="general", max_length=48)
    comment: Optional[str] = Field(default=None, max_length=1000)
    app_version: Optional[str] = Field(default=None, max_length=32)
    username: Optional[str] = Field(default=None, max_length=128)
    role: Optional[str] = Field(default=None, max_length=20)

# Mount modular routers
app.include_router(jwt_auth_router)
app.include_router(auth_router)
app.include_router(alerts_router)
app.include_router(feedback_router)
app.include_router(data_router)
app.include_router(pipeline_router)
app.include_router(officer_router)
app.include_router(farmer_router)


@app.get("/")
def root():
    return {
        "app": "GoviSense",
        "pilot_district": "Anuradhapura",
        "crops": ["big_onion", "chilli"],
        "database_dialect": get_active_dialect(),
        "status": "online"
    }


@app.get("/api/health")
def health():
    dialect = get_active_dialect()
    is_fallback = (dialect == "sqlite") and ("postgresql" in str(settings.database_url))
    d_ver = compute_data_version()
    m_ver = compute_model_version()
    g_commit = get_git_commit()

    data_age_days = 15
    try:
        if cached_df is not None and "date" in cached_df.columns:
            latest_date = pd.to_datetime(cached_df["date"]).max()
            data_age_days = max(1, (datetime.now() - latest_date).days)
    except Exception:
        data_age_days = 15

    with _MONITORING_LOCK:
        total_req = _MONITORING_METRICS["total_requests"]
        avg_ms = round(_MONITORING_METRICS["latency_ms_sum"] / total_req, 2) if total_req else 0.0
        metrics_snap = {
            "total_requests": total_req,
            "error_4xx": _MONITORING_METRICS["error_4xx"],
            "error_5xx": _MONITORING_METRICS["error_5xx"],
            "avg_latency_ms": avg_ms,
            "max_latency_ms": _MONITORING_METRICS["latency_ms_max"],
        }

    return {
        "status": "ok",
        "environment": os.getenv("GOVISENSE_ENV", "development"),
        "uptime_seconds": round(time.monotonic() - _SERVER_STARTED_AT, 1),
        "active_database": dialect,
        "dialect": dialect,
        "is_fallback": is_fallback,
        "data_age_days": data_age_days,
        "data_version": d_ver,
        "model_version": m_ver,
        "git_commit": g_commit,
        "timestamp": datetime.now(timezone.utc).isoformat(),
        "models_loaded": len(a1_models) == 2,
        "request_metrics": metrics_snap,
        "database": {
            "status": "connected",
            "dialect": dialect,
            "is_fallback": is_fallback,
            "primary_configured": "postgresql" if "postgresql" in str(settings.database_url) else dialect,
            "url_configured": bool(settings.database_url),
        }
    }


@app.post("/api/monitoring/client-event")
def record_client_telemetry(payload: ClientTelemetryPayload):
    """Non-sensitive client crash, latency, and sync-failure telemetry receiver."""
    if not payload.consent_given:
        return {"status": "SKIPPED_NO_CONSENT"}
    from govisense.db.models import ClientTelemetryModel, ensure_security_tables
    try:
        with get_session() as db:
            ensure_security_tables(db.get_bind())
            db.add(
                ClientTelemetryModel(
                    event_type=payload.event_type,
                    severity=payload.severity,
                    source=payload.source,
                    message=payload.message,
                    details=payload.details or {},
                )
            )
            db.commit()
    except Exception as exc:
        logger.warning("Monitoring event persistence failed: %s", exc)
    return {"status": "RECORDED"}


@app.get("/api/monitoring/summary", dependencies=[Depends(require_officer)])
def get_monitoring_summary(limit: int = Query(50, ge=1, le=200)):
    """Officer/Admin release health & API error/latency summary."""
    from govisense.db.models import ClientTelemetryModel, ensure_security_tables
    events = []
    try:
        with get_session() as db:
            ensure_security_tables(db.get_bind())
            rows = (
                db.query(ClientTelemetryModel)
                .order_by(ClientTelemetryModel.created_at.desc())
                .limit(limit)
                .all()
            )
            events = [
                {
                    "id": r.id,
                    "event_type": r.event_type,
                    "severity": r.severity,
                    "source": r.source,
                    "message": r.message,
                    "details": r.details or {},
                    "created_at": r.created_at.isoformat() if r.created_at else None,
                }
                for r in rows
            ]
    except Exception:
        events = []

    with _MONITORING_LOCK:
        total_req = _MONITORING_METRICS["total_requests"]
        metrics = {
            "total_requests": total_req,
            "error_4xx": _MONITORING_METRICS["error_4xx"],
            "error_5xx": _MONITORING_METRICS["error_5xx"],
            "avg_latency_ms": round(_MONITORING_METRICS["latency_ms_sum"] / total_req, 2) if total_req else 0.0,
            "max_latency_ms": _MONITORING_METRICS["latency_ms_max"],
        }
    return {
        "status": "ok",
        "uptime_seconds": round(time.monotonic() - _SERVER_STARTED_AT, 1),
        "metrics": metrics,
        "recent_events": events,
    }


@app.get("/api/app/status")
def get_app_status():
    """
    Mobile P1 app-lifecycle status endpoint:
    Returns minimum supported client version, maintenance mode banner,
    active incident banner, and official support contact details.
    """
    min_ver = os.getenv("GOVISENSE_MIN_MOBILE_VERSION", "1.0.0").strip()
    latest_ver = os.getenv("GOVISENSE_LATEST_MOBILE_VERSION", "1.0.0").strip()
    force_update = os.getenv("GOVISENSE_FORCE_UPDATE", "false").strip().lower() in ("1", "true", "yes")
    maintenance_mode = os.getenv("GOVISENSE_MAINTENANCE_MODE", "false").strip().lower() in ("1", "true", "yes")
    maintenance_banner = os.getenv("GOVISENSE_MAINTENANCE_MESSAGE", "").strip() or (
        "Scheduled maintenance in progress. Offline reports remain saved locally." if maintenance_mode else None
    )
    incident_banner = os.getenv("GOVISENSE_INCIDENT_BANNER", "").strip() or None
    return {
        "status": "maintenance" if maintenance_mode else "ok",
        "min_supported_version": min_ver,
        "latest_version": latest_ver,
        "force_update": force_update,
        "maintenance_mode": maintenance_mode,
        "maintenance_banner": maintenance_banner,
        "incident_banner": incident_banner,
        "support": {
            "email": os.getenv("GOVISENSE_SUPPORT_EMAIL", "support@govisense.lk"),
            "phone": os.getenv("GOVISENSE_SUPPORT_PHONE", "+94 11 269 4231"),
            "hours": "Mon-Fri 08:30-16:30 SLST",
        },
        "timestamp": datetime.now(timezone.utc).isoformat(),
    }


@app.post("/api/feedback/survey")
def submit_user_survey(payload: UserSurveyPayload):
    """P1 in-app user feedback & pilot usability survey endpoint."""
    from govisense.db.models import UserSurveyModel, ensure_security_tables
    try:
        with get_session() as db:
            ensure_security_tables(db.get_bind())
            db.add(
                UserSurveyModel(
                    username=payload.username,
                    role_code=payload.role,
                    rating=payload.rating,
                    category=payload.category.strip().lower(),
                    comment=payload.comment,
                    app_version=payload.app_version,
                )
            )
            db.commit()
    except Exception as exc:
        logger.warning("Survey persistence failed: %s", exc)
    return {
        "status": "RECORDED",
        "rating": payload.rating,
        "category": payload.category.strip().lower(),
    }


@app.get("/api/forecasts/latest")
def get_latest_forecasts(crop: Optional[str] = None):
    """Returns model estimates for the latest observed period, with provenance."""
    _ensure_models_loaded()
    results = {}
    spi_list = []

    requested_crop = crop if isinstance(crop, str) else None
    if requested_crop is not None and requested_crop not in ("big_onion", "chilli"):
        raise HTTPException(status_code=400, detail="Unsupported forecast crop")
    for crop in ([requested_crop] if requested_crop else ["big_onion", "chilli"]):
        latest_row = cached_df[cached_df["crop"] == crop].sort_values("date").iloc[-1]
        
        # AI 1
        if crop not in a1_models:
            raise HTTPException(
                status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                detail=f"A1 harvest model for '{crop}' is not loaded.",
            )
        a1_res = a1_models[crop].predict_row(latest_row)
        
        # Reported acreage is tracked separately: adding it to fitted historical
        # production would double-count overlapping farms and mismatch seasons.
        effective_supply_mt = a1_res.point_forecast

        # AI 3
        spi_res = spi_engine.compute_spi(
            crop=crop,
            forecast_supply_mt=effective_supply_mt,
            month=int(latest_row["month"]),
            target_date=str(latest_row["year_month"]),
            import_volume_mt=float(latest_row.get("import_volume_mt", 0.0))
        )
        spi_list.append(spi_res)

        # AI 2
        if crop not in a2_models:
            raise HTTPException(
                status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                detail=f"A2 price model for '{crop}' is not loaded.",
            )
        a2_res = a2_models[crop].forecast_step(latest_row, horizon=1)

        from govisense.api.monthly_forecasts import build_monthly_series
        history = cached_df[cached_df["crop"] == crop].sort_values("date")
        history = history.dropna(subset=a1_models[crop].features).tail(12)
        monthly_series = build_monthly_series(
            (row for _, row in history.iterrows()), a1_models[crop], spi_engine, crop
        )
        projection = []
        projection_label = None
        observation_cutoff = str(latest_row["year_month"])
        if settings.allow_stale_forecasts:
            from govisense.models.forecast_origin import forecast_from_origin

            observed = cached_df[cached_df["crop"] == crop].sort_values("date")
            if "source" in observed:
                observed = observed[observed["source"].isin(("real", "anchor", "interpolated"))]
            if "is_demo" in observed:
                observed = observed[~observed["is_demo"].fillna(True).astype(bool)]
            origin = pd.Timestamp(observed["date"].max())
            observation_cutoff = origin.strftime("%Y-%m")
            window_start = pd.Timestamp.now().to_period("M")
            window_end = window_start + 11
            projection_horizon = max(1, (window_end - origin.to_period("M")).n)
            steps = forecast_from_origin(observed, a1_models[crop], a2_models[crop], projection_horizon)
            for step in steps:
                step_period = pd.Period(str(step.row["year_month"]), freq="M")
                if not window_start <= step_period <= window_end:
                    continue
                pressure = spi_engine.compute_spi(
                    crop=crop,
                    forecast_supply_mt=step.supply.point_forecast,
                    month=int(step.row["month"]),
                    target_date=str(step.row["year_month"]),
                    import_volume_mt=float(step.row.get("import_volume_mt", 0.0)),
                )
                mid = pressure.scenarios["mid"]
                projection.append({
                    "period": str(step.row["year_month"]),
                    "supply_mt": mid.supply_mt,
                    "demand_mt": mid.demand_mt,
                    "spi_ratio": mid.spi_ratio,
                    "wholesale_price_p10": step.price.lower_bound,
                    "wholesale_price_p50": step.price.best_forecast,
                    "wholesale_price_p90": step.price.upper_bound,
                })
            projection_label = "Demonstration projection"
        results[crop] = {
            "monthly_series": monthly_series,
            "monthly_series_note": "Model estimates for the latest available data periods; not future forecasts or out-of-sample validation.",
            "monthly_projection": projection,
            "monthly_projection_note": projection_label or "Forward projections are enabled only in demonstration mode.",
            "forecast_label": projection_label,
            "observation_cutoff": observation_cutoff,
            "forecast_horizon_months": len(projection),
            "crop": crop,
            "crop_name": settings.crops[crop].name_en,
            "crop_name_si": settings.crops[crop].name_si,
            "target_period": str(latest_row["year_month"]),
            "data_available": True,
            "is_demo": False,
            "source_type": "historical_model_estimate",
            "forecast_note": "Estimate for the observed period; not a future forecast or held-out accuracy result",
            "ai1_harvest_forecast": {
                "point_forecast_mt": a1_res.point_forecast,
                "lower_bound_10_mt": a1_res.lower_bound_10,
                "upper_bound_90_mt": a1_res.upper_bound_90,
                "baseline_mt": a1_res.baseline_pred,
                "accounting_supply_mt": a1_res.accounting_supply_mt,
                "accounting_breakdown": a1_res.accounting_breakdown,
                "model_classification": getattr(a1_res, "model_classification", "agreement with CPP plan"),
                "data_quality": getattr(a1_res, "data_quality", "partial"),
                "method": getattr(a1_res, "method", "plan-based agronomic accounting"),
                "data_available": True,
            },
            "ai3_supply_pressure_index": {
                "spi_score": spi_res.spi_score,
                "spi_ratio": spi_res.spi_ratio,
                "spi_label": spi_res.spi_label,
                "projected_demand_mt": spi_res.projected_demand_mt,
                "gap_mt": spi_res.gap_mt,
                "action_summary": spi_res.action_summary,
                "data_available": True,
                "scenarios": {
                    k: {
                        "scenario": v.scenario,
                        "supply_mt": v.supply_mt,
                        "demand_mt": v.demand_mt,
                        "gap_mt": v.gap_mt,
                        "spi_ratio": v.spi_ratio,
                        "spi_score": v.spi_score,
                        "spi_label": v.spi_label,
                    }
                    for k, v in spi_res.scenarios.items()
                },
            },
            "ai2_price_forecast": {
                "wholesale_price_rs_kg": a2_res.best_forecast,
                "lower_bound_rs_kg": a2_res.lower_bound,
                "upper_bound_rs_kg": a2_res.upper_bound,
                "direction": a2_res.direction,
                "confidence": a2_res.direction_confidence,
                "selected_model": getattr(a2_res, "selected_model", "lightgbm"),
                "forecast_source": getattr(a2_res, "source", "model"),
                "data_available": True,
            }
        }

    # AI 4
    opt_output = optimizer.optimize_recommendations(spi_list, target_season="Upcoming Season")
    d_ver = compute_data_version()
    m_ver = compute_model_version()
    g_commit = get_git_commit()
    run_id = f"RUN-{g_commit[:7]}"

    # Phase 3.2: Persist pipeline execution and forecast snapshots to database
    db_down = False
    db_error = None
    try:
        with get_session() as session:
            run_rec = session.query(PipelineRunModel).filter(PipelineRunModel.run_id == run_id).first()
            if not run_rec:
                run_rec = PipelineRunModel(
                    run_id=run_id,
                    trigger="scheduled",
                    model_version=m_ver,
                    data_version=d_ver,
                    git_commit=g_commit[:40],
                    assumptions={
                        "loss_pct": 0.15,
                        "import_lead_weeks": 7,
                        "spi_bands": [0.8, 1.2],
                        "cif_colombo": settings.cif_colombo_rs_per_mt,
                    },
                )
                session.add(run_rec)
                session.commit()

            for crop, c_res in results.items():
                target_month = c_res["target_period"]
                snap = (
                    session.query(ForecastSnapshotModel)
                    .filter(
                        ForecastSnapshotModel.run_id == run_id,
                        ForecastSnapshotModel.crop_id == crop,
                        ForecastSnapshotModel.forecast_for_month == target_month,
                    )
                    .first()
                )
                ai1 = c_res["ai1_harvest_forecast"]
                ai3 = c_res["ai3_supply_pressure_index"]
                ai2 = c_res["ai2_price_forecast"]
                w_price = ai2.get("wholesale_price_rs_kg", 150.0)
                r_price = compute_modeled_retail_price(w_price, crop=crop)

                if not snap:
                    snap = ForecastSnapshotModel(
                        run_id=run_id,
                        crop_id=crop,
                        district=settings.pilot_district,
                        season=target_month,
                        forecast_for_month=target_month,
                        horizon_months=1,
                        price_p10=ai2.get("lower_bound_rs_kg"),
                        price_p50=w_price,
                        price_p90=ai2.get("upper_bound_rs_kg"),
                        retail_price_rs_kg=round(r_price, 2),
                        retail_price_method="CBSL-calibrated-margin",
                        supply_low_mt=ai1.get("lower_bound_10_mt"),
                        supply_mid_mt=ai1.get("point_forecast_mt", 0.0),
                        supply_high_mt=ai1.get("upper_bound_90_mt"),
                        demand_mt=ai3.get("projected_demand_mt", 0.0),
                        spi_ratio_low=ai3.get("scenarios", {}).get("low", {}).get("spi_ratio"),
                        spi_ratio_mid=ai3.get("spi_ratio", 1.0),
                        spi_ratio_high=ai3.get("scenarios", {}).get("high", {}).get("spi_ratio"),
                        spi_label=ai3.get("spi_label", "BALANCED"),
                        spi_raw=ai3.get("spi_score", 0.0),
                        gap_best_mt=ai3.get("gap_mt"),
                        gap_worst_mt=ai3.get("gap_mt"),
                        import_lead_weeks=settings.import_lead_time_weeks.get(crop, 7),
                        price_model_used=ai2.get("selected_model", "LightGBM"),
                        supply_model_used="A1-HarvestVolume",
                        confidence_badge="medium",
                        confidence_score=75.0,
                        data_quality="verified",
                        is_demo=False,
                    )
                    session.add(snap)
            session.commit()
    except Exception as e:
        logger.warning("Could not persist forecast snapshots to database: %s", e)
        db_down = True
        db_error = str(e)

    prov_meta = compute_dataset_provenance(cached_df)
    data_age_days = None
    if cached_df is not None and "date" in cached_df.columns and len(cached_df) > 0:
        try:
            max_dt = pd.to_datetime(cached_df["date"]).max()
            data_age_days = max(0, (pd.Timestamp.now() - max_dt).days)
        except Exception:
            pass

    if db_down:
        data_quality = "db_unavailable"
    elif data_age_days is not None and data_age_days > 60:
        data_quality = "outdated"
    else:
        data_quality = prov_meta["data_quality"]

    db_fallback = True if db_down else prov_meta["db_fallback"]
    notes = f"Database unavailable ({db_error}); forecast served from runtime cache." if db_down else None
    if data_age_days is not None and data_age_days > 60:
        age_note = f"Data is outdated: latest observation is {data_age_days} days old (>60 days)."
        notes = f"{age_note} {notes}" if notes else age_note

    return {
        "run_id": run_id,
        "data_version": d_ver,
        "model_version": m_ver,
        "data_quality": data_quality,
        "data_age_days": data_age_days,
        "data_available": True,
        "is_demo": bool(settings.allow_stale_forecasts or prov_meta["is_demo"]),
        "demonstration_mode": bool(settings.allow_stale_forecasts),
        "source_type": "historical_model_estimate",
            "forecast_note": "Estimate for the observed period; not a future forecast or held-out accuracy result",
        "db_fallback": db_fallback,
        "notes": notes,
        "served_model": "LightGBM-v2.1",
        "assumptions_ref": "docs/assumptions.md",
        "as_of": datetime.now(timezone.utc).strftime("%Y-%m-%d"),
        "pilot_district": settings.pilot_district,
        "crops": results,
        "ai4_optimization": {
            "solver_status": opt_output["solver_status"],
            "target_season": opt_output["target_season"],
            "recommendations": [
                {
                    "crop": a.crop,
                    "action_type": a.action_type,
                    "quantity": a.quantity,
                    "unit": a.unit,
                    "timeline": a.target_timeline,
                    "rationale": a.rationale,
                    "fair_farmgate_floor_rs_kg": a.fair_farmgate_floor_rs_kg,
                    "best_case_gap_mt": a.best_case_gap_mt,
                    "mid_case_gap_mt": a.mid_case_gap_mt,
                    "worst_case_gap_mt": a.worst_case_gap_mt,
                    "decision_deadline": a.decision_deadline,
                    "days_until_deadline": a.days_until_deadline,
                    "import_lead_time_weeks": a.import_lead_time_weeks,
                    "policy_option": a.policy_option,
                }
                for a in opt_output["actions"]
            ]
        }
    }


# SimulationRequest and simulate_scenario are imported from officer_router above.
# Keep direct callers and the HTTP endpoint on the same implementation.


# Farmer top-3 endpoint is registered via farmer_router (src/govisense/api/routes/farmer.py)
# to maintain single source of truth without route shadowing.
farmer_top3 = farmer_top3_recommendations


# ---------------------------------------------------------------------------
# Day 6 Endpoints: Feedback Loop, Confidence Rules, Decision Audit, Simulation
# ---------------------------------------------------------------------------

class PlantingReportPayload(BaseModel):
    crop_id: str
    season: str = "Maha 2025/2026"
    planned_area_ha: float
    actual_area_ha: float
    consent_given: bool
    pseudonymous_id: str
    harvest_outcome_mt: Optional[float] = None
    sale_price_rs_kg: Optional[float] = None
    sale_channel: Optional[str] = None
    notes: Optional[str] = None


class ReTriggerPayload(BaseModel):
    crop_id: str
    season: str = "Maha 2025/2026"
    target_month: int = 4
    suitable_land_ha: Optional[float] = None


class DecisionLogPayload(BaseModel):
    crop_id: str
    season: str = "Maha 2025/2026"
    officer_id: str
    action_type: str
    quantity: float
    unit: str
    rationale: str
    model_version: Optional[str] = None
    data_version: Optional[str] = "CBSL-HARTI-DOA-2024.12"
    assumptions: Optional[Dict[str, Any]] = None
    notes: Optional[str] = None


# Handled via feedback_router (@router.post("/api/feedback/planting-report"))
# @app.post("/api/feedback/planting-report")
def submit_planting_report(payload: PlantingReportPayload):
    """
    Item 7: Ingest actual planting report with consent and pseudonymous ID.
    Replaces planned area with reported area, and captures harvest & sale outcomes.
    Generates a NEW run_id and a NEW forecast snapshot per Proposal 2.10.
    """
    try:
        report = PlantingReport(
            crop_id=payload.crop_id,
            season=payload.season,
            planned_area_ha=payload.planned_area_ha,
            actual_area_ha=payload.actual_area_ha,
            consent_given=payload.consent_given,
            pseudonymous_id=payload.pseudonymous_id,
            harvest_outcome_mt=payload.harvest_outcome_mt,
            sale_price_rs_kg=payload.sale_price_rs_kg,
            sale_channel=payload.sale_channel,
            notes=payload.notes,
        )
        res = report_store.submit_report(report)

        # Retrigger pipeline with new run_id and new snapshot
        new_run_id = f"RUN-{uuid.uuid4().hex[:8].upper()}"
        retrigger_res = report_store.retrigger_crop(
            crop_id=payload.crop_id,
            season=payload.season,
        )

        try:
            with get_session() as session:
                snap = ForecastSnapshotModel(
                    run_id=new_run_id,
                    crop=payload.crop_id,
                    target_period=payload.season,
                    forecast_supply_mt=float(retrigger_res.total_reported_ha * 15.0 * 0.85),
                    projected_demand_mt=float(retrigger_res.previous_target_ha * 15.0 * 0.85),
                    gap_mt=float(retrigger_res.total_reported_ha * 15.0 * 0.85 - retrigger_res.previous_target_ha * 15.0 * 0.85),
                    spi_score=retrigger_res.new_spi,
                    spi_ratio=float(np.clip(1.0 + retrigger_res.new_spi, 0.4, 2.0)),
                    spi_label=retrigger_res.new_spi_label,
                    confidence_badge="medium",
                )
                session.add(snap)
                session.commit()
        except Exception:
            pass

        from dataclasses import asdict
        return {
            **res,
            "run_id": new_run_id,
            "retrigger": asdict(retrigger_res),
        }
    except ValueError as e:
        return {"status": "ERROR", "message": str(e)}


# Handled via feedback_router (@router.get("/api/feedback/planting-reports"))
# @app.get("/api/feedback/planting-reports")
def get_planting_reports(
    crop_id: Optional[str] = Query(None),
    season: Optional[str] = Query(None),
):
    """
    Item 7: Retrieve actual planting reports submitted by farmers / extension officers.
    """
    eff_crop = str(crop_id) if crop_id is not None and not hasattr(crop_id, "default") else None
    eff_season = str(season) if season is not None and not hasattr(season, "default") else None
    reports = report_store.get_reports(crop_id=eff_crop, season=eff_season)
    from dataclasses import asdict
    return [asdict(r) for r in reports]


# Handled via feedback_router (@router.post("/api/feedback/retrigger"))
# @app.post("/api/feedback/retrigger")
def retrigger_pipeline(payload: ReTriggerPayload):
    """
    Item 7: Re-trigger SPI and Target Area Calculator (A_rec) using actual
    cumulative reported planting area.
    """
    result = report_store.retrigger_crop(
        crop_id=payload.crop_id,
        season=payload.season,
        target_month=payload.target_month,
        suitable_land_ha=payload.suitable_land_ha,
    )
    from dataclasses import asdict
    return asdict(result)


# Handled via officer_router (@router.get("/api/confidence/badge"))
def get_confidence_badge(
    crop_id: str = "big_onion",
    data_age_days: int = 15,
    area_reported_share: float = 0.35,
    soil_ph_available: bool = True,
):
    """
    Item 8: Multi-factor confidence badge evaluation using the 5 operational rules.
    """
    # Look up crop model metrics if trained
    a1 = a1_models.get(crop_id)
    w_model = getattr(a1, "wape_model", 0.15)
    w_base = getattr(a1, "wape_baseline", 0.20)
    spi_val = crop_id != "chilli"  # chilli fails historical thesis correlation

    eval_res = evaluate_confidence_badge(
        crop_id=crop_id,
        data_age_days=data_age_days,
        area_reported_share=area_reported_share,
        model_wape=w_model,
        baseline_wape=w_base,
        spi_validated=spi_val,
        soil_ph_available=soil_ph_available,
    )
    from dataclasses import asdict
    res = asdict(eval_res)
    res["data_available"] = True
    res["is_demo"] = False
    res["source_type"] = "confidence_rules_engine"
    return res


@app.post("/api/history/log-action", dependencies=[Depends(require_officer)])
def log_officer_action(payload: DecisionLogPayload):
    """
    Item 8: Save officer action with model version, data version, and assumptions snapshot.
    """
    assump = payload.assumptions or {
        "loss_pct": 0.15,
        "import_lead_time_weeks": 7,
        "spi_bands": [0.8, 1.2],
        "pilot_district_share": HUB_SHARE.get(payload.crop_id, 0.1631),
        "notes": payload.notes,
    }
    record = DecisionRecord(
        crop_id=payload.crop_id,
        season=payload.season,
        officer_id=payload.officer_id,
        action_type=payload.action_type,
        quantity=payload.quantity,
        unit=payload.unit,
        rationale=payload.rationale,
        model_version=payload.model_version,
        data_version=payload.data_version or "CBSL-HARTI-DOA-2024.12",
        assumptions=assump,
    )
    return history_store.log_decision(record)


@app.get("/api/history/decisions")
def get_decision_history(
    crop_id: Optional[str] = Query(None),
    season: Optional[str] = Query(None),
    limit: int = Query(50),
):
    """
    Item 8: Retrieve audit decision log records with model, data, and assumption snapshots.
    """
    eff_crop = str(crop_id) if crop_id is not None and not hasattr(crop_id, "default") else None
    eff_season = str(season) if season is not None and not hasattr(season, "default") else None
    eff_limit = int(limit) if isinstance(limit, int) else 50

    records = history_store.list_decisions(crop_id=eff_crop, season=eff_season, limit=eff_limit)
    from dataclasses import asdict
    return [asdict(r) for r in records]


@app.get("/api/simulation/adoption")
def get_adoption_simulation(
    crop_id: str = Query("big_onion"),
    season_demand_mt: float = Query(26667.0),
    uncoordinated_supply_mt: float = Query(46000.0),
):
    """
    Item 9: Multi-agent market simulation at 0%, 30%, and 60% farmer adoption tiers.
    """
    return adoption_sim.simulate(
        crop=crop_id,
        season_demand_mt=season_demand_mt,
        uncoordinated_supply_mt=uncoordinated_supply_mt,
    )


# ---------------------------------------------------------------------------
# Database Persistence: Farmers & Officers Management
# ---------------------------------------------------------------------------

class FarmerPayload(BaseModel):
    pseudonymous_id: str
    district: str = "Anuradhapura"
    divisional_secretariat: Optional[str] = None
    total_land_ha: float = 1.0
    irrigation_type: str = "irrigated"  # irrigated or rainfed
    irrigation_subtype: Optional[str] = None  # major, minor, lift
    soil_type: Optional[str] = None
    soil_ph: Optional[float] = None
    consent_given: bool = True
    language: str = "si"


class OfficerPayload(BaseModel):
    officer_id: str
    name: str
    district: str = "Anuradhapura"
    division: Optional[str] = None
    role: str = "Agricultural Extension Officer"


class HarvestReportPayload(BaseModel):
    planting_report_id: str
    pseudonymous_id: str
    crop_id: str
    season: str = "Maha 2025/2026"
    area_harvested_ha: float
    harvest_date: Optional[str] = None
    harvest_quantity_kg: float
    loss_kg: float = 0.0
    quantity_sold_kg: float = 0.0
    quantity_stored_kg: float = 0.0
    sale_price_rs_kg: Optional[float] = None
    sale_channel: Optional[str] = None
    sale_month: Optional[int] = None
    problems: Optional[List[str]] = None
    notes: Optional[str] = None


@app.post("/api/database/init", dependencies=[Depends(require_admin)])
def initialize_database():
    """Explicitly initializes or verifies PostgreSQL database tables."""
    init_db()
    return {
        "status": "INITIALIZED",
        "dialect": get_active_dialect(),
        "data_available": True,
        "is_demo": False,
        "source_type": "database_admin",
        "tables": [
            "runs",
            "decision_history",
            "farmer_profiles",
            "officers",
            "users",
            "planting_reports",
            "harvest_reports",
            "forecast_snapshots",
            "data_catalogue",
            "monthly_data",
            "alerts",
            "alert_status",
        ],
    }


@app.get("/api/farmers")
def list_farmers(district: Optional[str] = Query(None)):
    """Retrieve pseudonymous farmer profiles from persistent PostgreSQL database."""
    eff_district = str(district) if district is not None and not hasattr(district, "default") else None
    with get_session() as session:
        q = session.query(FarmerProfileModel)
        if eff_district:
            q = q.join(DistrictModel, FarmerProfileModel.district_id == DistrictModel.district_id).filter(
                DistrictModel.name == eff_district
            )
        farmers = q.order_by(FarmerProfileModel.pseudonymous_id.asc()).all()
        return [f.to_dict() for f in farmers]


@app.post("/api/farmers")
def register_farmer(payload: FarmerPayload):
    """Register or update pseudonymous farmer profile in persistent PostgreSQL database."""
    with get_session() as session:
        dist_id = resolve_district_id(session, payload.district)
        div_id = resolve_division_id(session, dist_id, payload.divisional_secretariat)
        farmer = FarmerProfileModel(
            pseudonymous_id=payload.pseudonymous_id,
            district_id=dist_id,
            division_id=div_id,
            total_land_ha=payload.total_land_ha,
            irrigation_code=normalize_irrigation_code(payload.irrigation_type, payload.irrigation_subtype),
            soil_code=normalize_soil_code(payload.soil_type),
            soil_ph=payload.soil_ph,
            consent_given=payload.consent_given,
            lang_code=normalize_lang_code(payload.language),
        )
        session.merge(farmer)
        session.commit()
        return {"status": "SUCCESS", "farmer": farmer.to_dict()}


@app.get("/api/officers")
def list_officers(district: Optional[str] = Query(None)):
    """Retrieve registered agricultural officers from persistent PostgreSQL database."""
    eff_district = str(district) if district is not None and not hasattr(district, "default") else None
    with get_session() as session:
        q = session.query(OfficerModel)
        if eff_district:
            q = q.join(DistrictModel, OfficerModel.district_id == DistrictModel.district_id).filter(
                DistrictModel.name == eff_district
            )
        officers = q.order_by(OfficerModel.officer_id.asc()).all()
        return [o.to_dict() for o in officers]


@app.post("/api/officers")
def register_officer(payload: OfficerPayload):
    """Register or update agricultural extension officer in persistent PostgreSQL database."""
    with get_session() as session:
        dist_id = resolve_district_id(session, payload.district)
        div_id = resolve_division_id(session, dist_id, payload.division)
        desig_id = resolve_designation_id(session, payload.role)
        officer = OfficerModel(
            officer_id=payload.officer_id,
            name=payload.name,
            district_id=dist_id,
            division_id=div_id,
            designation_id=desig_id,
        )
        session.merge(officer)
        session.commit()
        return {"status": "SUCCESS", "officer": officer.to_dict()}


# Handled via feedback_router (@router.post("/api/feedback/harvest-report"))
# @app.post("/api/feedback/harvest-report")
def submit_harvest_report(payload: HarvestReportPayload):
    """
    Stage 2 Feedback Loop: Captures realized post-harvest yield, losses, and market prices.
    Enforces check that sold + lost + stored does not exceed harvest quantity.
    """
    disposed = payload.loss_kg + payload.quantity_sold_kg + payload.quantity_stored_kg
    if payload.harvest_quantity_kg > 0 and disposed > (payload.harvest_quantity_kg * 1.05):
        return {
            "status": "ERROR",
            "message": f"Disposed quantity ({disposed} kg) exceeds harvest quantity ({payload.harvest_quantity_kg} kg).",
        }

    with get_session() as session:
        cid = ensure_crop_exists(session, payload.crop_id)
        season_id = resolve_season_id(session, payload.season)
        parent = session.query(PlantingReportModel).filter_by(report_id=payload.planting_report_id).first()
        if not parent:
            ensure_farmer_profile(
                session,
                pseudonymous_id=payload.pseudonymous_id,
                total_land_ha=max(50.0, float(payload.area_harvested_ha)),
                consent_given=True,
            )
            parent = PlantingReportModel(
                report_id=payload.planting_report_id,
                pseudonymous_id=payload.pseudonymous_id,
                crop_id=cid,
                season_id=season_id,
                planned_area_ha=payload.area_harvested_ha,
                actual_area_ha=payload.area_harvested_ha,
                irrigation_code="irrigated",
                consent_given=True,
            )
            session.add(parent)
            session.flush()

        harvest = HarvestReportModel(
            planting_report_id=payload.planting_report_id,
            area_harvested_ha=payload.area_harvested_ha,
            harvest_quantity_kg=payload.harvest_quantity_kg,
            loss_kg=payload.loss_kg,
            quantity_sold_kg=payload.quantity_sold_kg,
            quantity_stored_kg=payload.quantity_stored_kg,
            sale_price_rs_kg=payload.sale_price_rs_kg,
            channel_code=normalize_sale_channel(payload.sale_channel),
            sale_month=payload.sale_month,
            notes=payload.notes,
        )
        session.add(harvest)
        session.flush()
        for prob in (payload.problems or []):
            session.add(HarvestReportProblemModel(harvest_id=harvest.harvest_id, problem_code=str(prob)[:50]))
        session.commit()
        return {"status": "ACCEPTED", "harvest": harvest.to_dict()}


# ===========================================================================
# Dashboard Screen API Endpoints
# ===========================================================================

class LoginPayload(BaseModel):
    username: str
    password: str
    role: Optional[str] = "officer"


@app.get("/api/forecasts/gap-timeline")
def get_gap_timeline(
    crop_id: Optional[str] = Query(None),
    season: str = Query("Maha 2025/2026"),
    lead_weeks: Optional[int] = Query(None),
):
    """
    Dashboard Screen: Gap & Import Timeline
    Supplies best/worst/expected gap bounds, decision deadlines, and lead-time constraints.
    """
    _ensure_models_loaded()
    eff_crop = str(crop_id) if crop_id is not None and not hasattr(crop_id, "default") else None
    eff_season = str(season) if season is not None and not hasattr(season, "default") else (getattr(season, "default", "Maha 2025/2026") or "Maha 2025/2026")
    crops_to_run = [eff_crop] if eff_crop in ["big_onion", "chilli"] else ["big_onion", "chilli"]
    timelines = []

    for crop in crops_to_run:
        req = settings.crops[crop]
        now = pd.Timestamp.now()
        eff_lead_weeks = int(lead_weeks) if (lead_weeks is not None and not hasattr(lead_weeks, "default")) else settings.import_lead_time_weeks.get(crop, 7)
        # Decision deadline: T_harvest - lead_time_weeks (approx 14 weeks from season baseline)
        deadline_date = (now + pd.Timedelta(weeks=max(1, 14 - eff_lead_weeks))).strftime("%Y-%m-%d")
        days_remaining = max(0, (pd.Timestamp(deadline_date) - now).days)

        # Retrieve AI 3 SPI and gap
        latest_row = cached_df[cached_df["crop"] == crop].sort_values("date").iloc[-1]
        a1_res = a1_models[crop].predict_row(latest_row)
        spi_res = spi_engine.compute_spi(
            crop=crop,
            forecast_supply_mt=a1_res.point_forecast,
            month=int(latest_row["month"]),
            target_date=str(latest_row["year_month"]),
        )

        mid_gap = spi_res.gap_mt
        # Best scenario: lower demand or higher yield
        best_gap = round(mid_gap * 0.7 if mid_gap < 0 else mid_gap * 1.3, 1)
        worst_gap = round(mid_gap * 1.4 if mid_gap < 0 else mid_gap * 0.6, 1)

        action = "Dynamic JIT Import (Import later)" if mid_gap < -2000 else (
            "Buffer Storage Reservation" if mid_gap > 1000 else "Maintain Planned Strategy"
        )

        options = [
            {"id": "IMPORT_NOW", "label": "Immediate Import Authorization", "lead_weeks": eff_lead_weeks, "feasible": days_remaining > 0},
            {"id": "IMPORT_LATER", "label": "Dynamic JIT Import (Wait for planting report)", "lead_weeks": eff_lead_weeks, "feasible": days_remaining >= 14},
            {"id": "HOLD_STORAGE_BUFFER", "label": "Buffer Storage Reservation", "capacity_mt": 4500.0, "feasible": mid_gap > 0},
            {"id": "DELAY_IMPORT", "label": "Delay / Defer Import (Maintain Current Extent)", "feasible": True},
        ]

        timelines.append({
            "crop_id": crop,
            "crop_name": req.name_en,
            "season": season,
            "target_period": str(latest_row["year_month"]),
            "decision_deadline": deadline_date,
            "import_lead_weeks": eff_lead_weeks,
            "days_remaining": days_remaining,
            "gap_mid_mt": mid_gap,
            "gap_best_mt": best_gap,
            "gap_worst_mt": worst_gap,
            "projected_demand_mt": spi_res.projected_demand_mt,
            "expected_supply_mt": a1_res.point_forecast,
            "spi_ratio": spi_res.spi_ratio,
            "spi_label": spi_res.spi_label,
            "recommended_action": action,
            "options": options,
            "storage_buffer_capacity_mt": 4500.0,
            "fair_floor_price_rs_kg": req.min_fair_farmgate_price,
            "status": "Action Required" if days_remaining <= 21 else "Monitoring",
        })

    d_ver = compute_data_version()
    m_ver = compute_model_version()
    g_commit = get_git_commit()
    prov_meta = compute_dataset_provenance(cached_df)

    return {
        "run_id": f"RUN-{g_commit[:7]}",
        "data_version": d_ver,
        "model_version": m_ver,
        "data_quality": prov_meta["data_quality"],
        "is_demo": prov_meta["is_demo"],
        "db_fallback": prov_meta["db_fallback"],
        "served_model": "HiGHS-LP + A3-SPI",
        "assumptions_ref": "docs/assumptions.md",
        "timelines": timelines,
    }


@app.get("/api/gap")
def get_gap_alias(
    crop_id: Optional[str] = Query(None),
    season: str = Query("Maha 2025/2026"),
    lead_weeks: Optional[int] = Query(None),
):
    """Alias for /api/forecasts/gap-timeline supporting API contract."""
    return get_gap_timeline(crop_id=crop_id, season=season, lead_weeks=lead_weeks)


@app.get("/api/forecasts/price-outlook")
def get_price_outlook(crop_id: Optional[str] = Query(None)):
    """
    Dashboard Screen: Price Outlook
    Provides P10/P50/P90 probabilistic price bands, retail comparisons, and model attribution.
    """
    _ensure_models_loaded()
    eff_crop = str(crop_id) if crop_id is not None and not hasattr(crop_id, "default") else None
    crops_to_run = [eff_crop] if eff_crop in ["big_onion", "chilli"] else ["big_onion", "chilli"]
    outlooks = {}

    for crop in crops_to_run:
        req = settings.crops[crop]
        latest_row = cached_df[cached_df["crop"] == crop].sort_values("date").iloc[-1]
        a2_res = a2_models[crop].forecast_step(latest_row, horizon=1)

        p50 = float(a2_res.best_forecast)
        p10 = float(a2_res.lower_bound)
        p90 = float(a2_res.upper_bound)
        retail_p50 = float(a2_res.modeled_retail_price)
        monthly_forecast = []
        observation_cutoff = str(latest_row["year_month"])
        if settings.allow_stale_forecasts:
            from govisense.models.forecast_origin import forecast_from_origin

            observed = cached_df[cached_df["crop"] == crop].sort_values("date")
            if "source" in observed:
                observed = observed[observed["source"].isin(("real", "anchor", "interpolated"))]
            if "is_demo" in observed:
                observed = observed[~observed["is_demo"].fillna(True).astype(bool)]
            observation_cutoff = pd.Timestamp(observed["date"].max()).strftime("%Y-%m")
            origin = pd.Timestamp(observed["date"].max())
            window_start = pd.Timestamp.now().to_period("M")
            window_end = window_start + 11
            projection_horizon = max(1, (window_end - origin.to_period("M")).n)
            for step in forecast_from_origin(observed, a1_models[crop], a2_models[crop], projection_horizon):
                step_period = pd.Period(str(step.row["year_month"]), freq="M")
                if not window_start <= step_period <= window_end:
                    continue
                monthly_forecast.append({
                    "period": str(step.row["year_month"]),
                    "farmgate_p10": float(step.price.lower_bound),
                    "farmgate_p50": float(step.price.best_forecast),
                    "farmgate_p90": float(step.price.upper_bound),
                    "retail_p10": float(step.price.retail_band_low),
                    "retail_p50": float(step.price.modeled_retail_price),
                    "retail_p90": float(step.price.retail_band_high),
                })

        # Pull past 6 months trend
        past_6 = cached_df[cached_df["crop"] == crop].sort_values("date").tail(6)
        history_points = [
            {
                "date": str(r["year_month"]),
                "farmgate": float(r["farmgate_price_rs_kg"]),
                "retail": float(
                    r.get("retail_price_rs_kg")
                    if pd.notna(r.get("retail_price_rs_kg"))
                    else compute_modeled_retail_price(float(r["farmgate_price_rs_kg"]), crop=crop)
                ),
            }
            for _, r in past_6.iterrows()
        ]

        outlooks[crop] = {
            "crop_id": crop,
            "crop_name": req.name_en,
            "target_period": str(latest_row["year_month"]),
            "farmgate_price": {
                "p10": p10,
                "p50": p50,
                "p90": p90,
            },
            "retail_price": {
                "p10": float(a2_res.retail_band_low),
                "p50": retail_p50,
                "p90": float(a2_res.retail_band_high),
            },
            "fair_floor_price_rs_kg": req.min_fair_farmgate_price,
            "direction": a2_res.direction,
            "confidence_score": round(a2_res.direction_confidence * 100, 1),
            "confidence_badge": "high" if a2_res.direction_confidence > 0.75 else "medium",
            "price_model_used": "SARIMAX-LightGBM-ensemble",
            "supply_model_used": "A1-VolumeForecaster",
            "historical_trend": history_points,
            "monthly_forecast": monthly_forecast,
            "forecast_horizon_months": len(monthly_forecast),
            "forecast_label": "Demonstration projection" if settings.allow_stale_forecasts else "Latest-period model estimate",
            "observation_cutoff": observation_cutoff,
        }

    d_ver = compute_data_version()
    m_ver = compute_model_version()
    g_commit = get_git_commit()
    prov_meta = compute_dataset_provenance(cached_df)

    data_age_days = None
    if cached_df is not None and "date" in cached_df.columns and len(cached_df) > 0:
        try:
            max_dt = pd.to_datetime(cached_df["date"]).max()
            data_age_days = max(0, (pd.Timestamp.now() - max_dt).days)
        except Exception:
            pass

    if data_age_days is not None and data_age_days > 60:
        data_quality = "outdated"
    else:
        data_quality = prov_meta["data_quality"]

    return {
        "run_id": f"RUN-{g_commit[:7]}",
        "data_version": d_ver,
        "model_version": m_ver,
        "data_quality": data_quality,
        "data_age_days": data_age_days,
        "is_demo": bool(settings.allow_stale_forecasts or prov_meta["is_demo"]),
        "demonstration_mode": bool(settings.allow_stale_forecasts),
        "db_fallback": prov_meta["db_fallback"],
        "served_model": "SARIMAX-LightGBM-ensemble",
        "assumptions_ref": "docs/assumptions.md",
        "crops": outlooks,
    }


# ---------------------------------------------------------------------------
# Re-exports & Aliases for Modular Routers (Phase 3.7 & 3.8)
# ---------------------------------------------------------------------------

from govisense.api.routes.data import (
    get_adoption_summary,
    list_data_catalogue,
    get_latest_prices,
    get_evaluation_scoreboard,
)
from govisense.api.routes.alerts import (
    get_alerts as list_alerts,
    acknowledge_alert as _route_acknowledge_alert,
    ask_officer_question as _route_ask_officer_question,
    add_officer_note,
)


def acknowledge_alert(
    alert_id: str,
    req: Optional[Any] = None,
    payload: Optional[Any] = None,
) -> Dict[str, Any]:
    """Compatibility wrapper accepting either `req=` or `payload=` for direct Python callers."""
    return _route_acknowledge_alert(alert_id=alert_id, req=payload or req)


def ask_officer_inquiry(
    alert_id: str,
    req: Any,
    db: Optional[Any] = None,
    current_user: Optional[Dict[str, Any]] = None,
) -> Dict[str, Any]:
    """Compatibility wrapper preserving legacy `INQUIRY_SENT` status for direct Python callers."""
    res = _route_ask_officer_question(alert_id=alert_id, req=req, db=db, current_user=current_user)
    return {**res, "status": "INQUIRY_SENT"}


ask_officer_on_alert = ask_officer_inquiry
from govisense.api.routes.officer import (
    list_runs as list_pipeline_runs,
    get_run_detail as get_pipeline_run_by_id,
    record_officer_decision,
    simulate_scenario,
)
from govisense.api.routes.feedback import (
    submit_planting_report,
    submit_harvest_report,
    list_ground_reports,
    retrigger_pipeline,
)
from govisense.api.routes.farmer import (
    farmer_top3_recommendations as farmer_top3,
)


def fill_forecast_actuals(
    crop_id: str,
    season: str,
    actual_price_rs_kg: Optional[float] = None,
    actual_production_mt: Optional[float] = None,
) -> int:
    """
    Records realized actuals in monthly_data (read by v_forecast_latest view)
    and returns the count of matching forecast_snapshots for that crop & season.
    """
    with get_session() as session:
        season_row = session.query(SeasonModel).filter(SeasonModel.label == season).first()
        q = session.query(ForecastSnapshotModel).filter(ForecastSnapshotModel.crop_id == crop_id)
        if season_row:
            q = q.filter(
                ForecastSnapshotModel.forecast_for_month >= season_row.start_date,
                ForecastSnapshotModel.forecast_for_month <= season_row.end_date,
            )
        snaps = q.all()
        if snaps and (actual_price_rs_kg is not None or actual_production_mt is not None):
            target = snaps[-1]
            md = (
                session.query(MonthlyDataModel)
                .filter(
                    MonthlyDataModel.crop_id == target.crop_id,
                    MonthlyDataModel.district_id == target.district_id,
                    MonthlyDataModel.month == target.forecast_for_month,
                )
                .first()
            )
            if md:
                if actual_price_rs_kg is not None:
                    md.wholesale_price_rs_kg = actual_price_rs_kg
                if actual_production_mt is not None:
                    md.production_mt = actual_production_mt
            else:
                session.add(
                    MonthlyDataModel(
                        crop_id=target.crop_id,
                        district_id=target.district_id,
                        month=target.forecast_for_month,
                        wholesale_price_rs_kg=actual_price_rs_kg,
                        production_mt=actual_production_mt,
                        source_type="real",
                    )
                )
            session.commit()
        return len(snaps)


@app.get("/api/market-prices", response_model=MarketPricesResponse, tags=["Prices"])
@app.get("/api/prices", response_model=MarketPricesResponse, tags=["Prices"])
def get_market_prices(category: Optional[str] = None):
    """
    Task 15 (P1): Returns latest benchmark wholesale and retail DEC market prices from CBSL & HARTI.
    Supports filtering by category (e.g. vegetable, pulse, cereal, spice).
    """
    with get_db_session() as db:
        query = db.query(MarketPriceRecord)
        if category and category.lower() != "all":
            cat_norm = {"grain": "cereal", "tuber": "vegetable"}.get(category.lower(), category.lower())
            query = query.join(CropModel, MarketPriceRecord.crop_id == CropModel.crop_id).filter(
                CropModel.category_code == cat_norm
            )
        records = query.all()
        prices_list = [MarketPriceItemResponse(**r.to_dict()) for r in records]
        return MarketPricesResponse(
            data_available=True,
            is_demo=False,
            source_type="cbsl_harti_market_bulletin",
            total=len(prices_list),
            prices=prices_list,
        )







