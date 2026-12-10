from govisense.api.main import get_latest_forecasts
from govisense.api.routes.feedback import submit_planting_report, retrigger_pipeline, PlantingReportPayload, ReTriggerPayload
from govisense.db.session import init_db


def test_report_recalculates_acreage_without_fabricating_model_forecasts():
    init_db()

    # 1. Baseline forecast before new report
    before_forecast = get_latest_forecasts()
    bo_before = before_forecast["crops"]["big_onion"]["ai3_supply_pressure_index"]
    supply_before = bo_before["scenarios"]["mid"]["supply_mt"]
    gap_before = bo_before["gap_mt"]

    # 2. Post a real farmer planting report
    payload = PlantingReportPayload(
        crop="big_onion",
        crop_id="big_onion",
        district="Anuradhapura",
        season="Maha 2025/2026",
        planned_area_ha=30.0,
        actual_area_ha=30.0,
        consent_given=True,
        pseudonymous_id="RETRIGGER-VERIFY-001"
    )
    post_res = submit_planting_report(payload)
    assert post_res["status"] == "ACCEPTED"
    assert "report_id" in post_res

    # 3. Call retrigger endpoint and check refit
    retrigger_payload = ReTriggerPayload(
        crop_id="big_onion",
        season="Maha 2025/2026",
        target_month=5,
    )
    retrigger_res = retrigger_pipeline(retrigger_payload)
    assert retrigger_res["retrained"] is False
    assert retrigger_res["recalculated"] is True
    assert retrigger_res["forecast_snapshot_created"] is False
    assert retrigger_res["refit_inputs"]["refit_price_p50"] is None
    assert "RUN-RETRIGGER-" in retrigger_res["run_id"]
    assert "refit_inputs" in retrigger_res
    assert retrigger_res["refit_inputs"]["reported_area_ha"] >= 30.0
    assert retrigger_res["refit_inputs"]["effective_supply_mt"] > 0

    # 4. A reported-area recalculation must not alter historical model supply.
    after_forecast = get_latest_forecasts()
    bo_after = after_forecast["crops"]["big_onion"]["ai3_supply_pressure_index"]
    supply_after = bo_after["scenarios"]["mid"]["supply_mt"]
    gap_after = bo_after["gap_mt"]

    assert supply_after == supply_before
    assert gap_after == gap_before
