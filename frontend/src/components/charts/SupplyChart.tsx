import { MONTHS } from "../../types"
import type { CropForecastData } from "../../api"

type MonthlyEstimate = NonNullable<CropForecastData["monthly_series"]>[number]

function monthIndex(period: string): number | null {
  const match = /^\d{4}-(\d{2})$/.exec(period)
  if (!match) return null
  const month = Number(match[1])
  return month >= 1 && month <= 12 ? month - 1 : null
}

function pressure(supply: number, demand: number): number | null {
  if (!Number.isFinite(supply) || !Number.isFinite(demand) || demand <= 0) return null
  return (supply - demand) / demand
}

function riskFor(value: number | null): "shortage" | "balanced" | "oversupply" | "unknown" {
  if (value === null) return "unknown"
  if (value > 0.15) return "oversupply"
  if (value < -0.15) return "shortage"
  return "balanced"
}

export function SupplyChart({
  apiCropData,
  selectedMonth,
  onSelectMonth,
}: {
  selectedMonth: number
  onSelectMonth: (month: number) => void
  apiCropData?: CropForecastData
}) {
  const displaySeries: MonthlyEstimate[] = apiCropData?.monthly_projection?.length
    ? apiCropData.monthly_projection
    : apiCropData?.monthly_series || []
  const series: MonthlyEstimate[] = displaySeries.filter(
    (point) =>
      typeof point.period === "string" &&
      Number.isFinite(point.supply_mt) &&
      Number.isFinite(point.demand_mt),
  )
  const maxValue = Math.max(0, ...series.flatMap((point) => [point.supply_mt, point.demand_mt]))
  const selected = series.find((point) => monthIndex(point.period) === selectedMonth)
  const isAvailable = apiCropData?.data_available === true && apiCropData.is_demo !== true

  return (
    <div className="chart-wrap">
      <div className="chart-legend" aria-label="Chart legend">
        <span>Backend supply estimate</span>
        <span>Backend demand estimate</span>
      </div>
      <div className="chart-canvas">
        {series.length > 0 ? (
          <div
            className="original-scenario-chart"
            style={{ gridTemplateColumns: `repeat(${series.length}, minmax(0, 1fr))` }}
            aria-label="Monthly backend supply and demand estimates"
          >
            {series.map((point) => {
              const scale = maxValue > 0 ? 100 / maxValue : 0
              return (
                <div className="original-scenario-column" key={point.period}>
                  <div
                    className="original-bars"
                    style={{ height: 120, display: "flex", alignItems: "end", justifyContent: "center", gap: 4 }}
                    aria-label={`${point.period}: supply ${point.supply_mt} MT, demand ${point.demand_mt} MT`}
                  >
                    <div className="original-bar" style={{ height: `${point.supply_mt * scale}%` }} />
                    <div className="original-bar original-bar--demand_mt" style={{ height: `${point.demand_mt * scale}%` }} />
                  </div>
                  <strong>{point.period}</strong>
                  <small>
                    Supply {point.supply_mt.toLocaleString()} / Demand {point.demand_mt.toLocaleString()} MT
                  </small>
                </div>
              )
            })}
          </div>
        ) : (
          <p className="original-empty">Monthly supply and demand estimates are unavailable.</p>
        )}
        {(apiCropData?.monthly_projection_note || apiCropData?.monthly_series_note) && (
          <p className="original-empty">
            {apiCropData.monthly_projection?.length
              ? `${apiCropData.forecast_label || "Projection"} from observed cutoff ${apiCropData.observation_cutoff || "unknown"}.`
              : apiCropData.monthly_projection_note || apiCropData.monthly_series_note}
          </p>
        )}
        {selected && (
          <p className="original-empty">
            Selected period {selected.period}: supply {selected.supply_mt.toLocaleString()} MT,
            demand {selected.demand_mt.toLocaleString()} MT.
          </p>
        )}
      </div>
      <div className="spi-strip-header">
        <span className="spi-strip-title">Supply pressure by available month</span>
        <span className="original-confidence">
          {isAvailable ? "Backend estimates" : "Backend unavailable"}
        </span>
      </div>
      <div className="spi-strip" aria-label="Supply pressure from backend monthly estimates">
        {MONTHS.map((month, index) => {
          const point = series.find((item) => monthIndex(item.period) === index)
          const spi = point ? pressure(point.supply_mt, point.demand_mt) : null
          const risk = riskFor(spi)
          return (
            <button
              key={month}
              className={`spi-month spi-month--${risk} ${index === selectedMonth ? "spi-month--active" : ""}`}
              onClick={() => onSelectMonth(index)}
              type="button"
              aria-label={`${month}: ${spi === null ? "Not available" : risk}`}
            >
              <span>{month}</span>
              <strong>{spi === null ? "—" : spi > 0 ? `+${spi.toFixed(2)}` : spi.toFixed(2)}</strong>
            </button>
          )
        })}
      </div>
    </div>
  )
}
