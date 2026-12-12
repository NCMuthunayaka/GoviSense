import assert from "node:assert/strict"
import { test } from "node:test"
import { readFileSync } from "node:fs"
import ts from "typescript"

// Evaluate the production mapper without network-dependent service methods.
const source = readFileSync(new URL("../src/services/farmerService.ts", import.meta.url), "utf8")
const mapper = source.slice(source.indexOf("export function mapApiCropToCropItem"), source.indexOf("export class FarmerService"))
const compiled = ts.transpileModule(`const CROP_IMAGE_MAP = {};\n${mapper}`, {
  compilerOptions: { module: ts.ModuleKind.ESNext, target: ts.ScriptTarget.ES2022 },
}).outputText
const { mapApiCropToCropItem: map } = await import(`data:text/javascript;base64,${Buffer.from(compiled).toString("base64")}`)

test("missing forecasts stay missing and zero suitability is preserved", () => {
  const crop = map({ crop_id: "tomato", crop_name: "Tomato", fit_score: 0, spi_band_at_harvest: "Unknown" }, 10)
  assert.equal(crop.profitRange.min, null)
  assert.equal(crop.profitRange.max, null)
  assert.equal(crop.spiScore, null)
  assert.equal(crop.risk, "unknown")
  assert.equal(crop.confidence, "Low")
  assert.match(crop.fitBadge.en, /^0%/)
  assert.equal(crop.name.si, "Tomato")
})

test("unknown suitability is distinct from a zero score and partial fit is labelled", () => {
  assert.equal(map({ crop_id: "tomato", fit_score: 0, suitability_score_available: false }, 1).fitBadge.en, "Fit not assessed")
  assert.match(map({ crop_id: "tomato", fit_score: 100, recommendation_level: "preliminary" }, 1).fitBadge.en, /partial fit/)
})

test("margin uses backend per-acre costs, preserving losses", () => {
  const crop = map({ crop_id: "big_onion", status: "PAUSED", allocated_ha: 0,
    expected_net_profit_per_acre: { p10_rs_per_acre: -2500, p90_rs_per_acre: 0, p10_total_profit_lkr: -5000, p90_total_profit_lkr: 0 },
    spi_band_at_harvest: "Glut", spi_ratio_at_harvest: 1.4,
    expected_yield_mt_ha: 10, estimated_cost_per_acre_rs: 40000,
  }, 999)
  assert.equal(crop.profitRange.min, -2500)
  assert.equal(crop.profitRange.max, 0)
  assert.equal(crop.risk, "oversupply")
  assert.equal(crop.spiScore, 1.4)
  assert.equal(crop.plantingPaused, true)
  assert.match(crop.expectedYieldPerAcre.en, /4,047/)
  assert.match(crop.estimatedCostPerAcre.en, /40,000/)
})
