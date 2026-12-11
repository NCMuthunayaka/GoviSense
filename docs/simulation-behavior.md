# Officer simulation: loss and demand month

Updated 11 December 2026. This supersedes the earlier audit's double-loss and fixed-August findings for `/api/simulate`.

The officer screen has a separate **Demand month** selector. The API accepts integer `month` values 1–12; when omitted, it uses the current Sri Lanka calendar month. District and season selectors do not change this scenario. Demand remains an estimate based on a seasonal calendar factor, not a live or year-specific demand forecast.

Calculation:

```text
gross_harvest = area × yield
net_domestic_supply = gross_harvest × (1 − loss)
effective_supply = net_domestic_supply + imports × import_absorption_factor
gap = effective_supply − estimated_demand_for_selected_month
```

Gross harvest is passed to the SPI engine, which subtracts loss once. The legacy `simulated_supply_mt` field is net domestic supply. `effective_supply_mt` includes the import contribution. Each scenario's `supply_mt` is available supply on the same basis as its demand and gap; `gross_harvest_mt` identifies its pre-loss harvest. Existing SPI display clipping remains unchanged.

For big onion, 1,000 ha, 15 MT/ha, 15% loss and zero imports:

| Demand month | Available supply | Estimated demand | Gap |
|---|---:|---:|---:|
| August | 12,750 MT | 11,606.2 MT | +1,143.8 MT |
| December | 12,750 MT | 14,223.3 MT | −1,473.3 MT |

These are calculated scenarios, not observed production. Historical audit screenshots and responses predate this correction. This change does not resolve other data freshness, forecast or evaluation limitations.

Regression checks: `tests/test_simulation_unit.py` exercises the actual router through FastAPI TestClient without database startup, including loss, imports, month changes, zero area and invalid inputs. `frontend/tests/simulation.test.mjs` checks request transport and input validation. Frontend type checking and production build also pass.
