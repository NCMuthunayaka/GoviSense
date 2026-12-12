import type {
  CropItem,
  AlertItem,
  FarmerProfileData,
  PlantingReportData,
  MarketRisk,
  LocalizedString,
} from "../types/farmer"
import {
  fetchFarmerTop3,
  fetchAlerts,
  submitPlantingReportApi,
  submitHarvestReportApi,
  fetchServerIdentity,
  askOfficerInquiryApi,
  type ServerIdentity,
} from "../api"
import { getSriLankaSeason } from "../utils/sriLankaSeason"

// Identity is populated only from an authenticated backend response.
export const initialFarmerProfile: FarmerProfileData = {
  farmerId: "", name: "", district: "", division: "", totalLandAcres: 0,
  primaryCropInterest: "", pseudonymousConsent: false, dataVersion: "", lastSyncTime: "",
}

function createFarmerProfile(): FarmerProfileData {
  return { ...initialFarmerProfile }
}

const CROP_IMAGE_MAP: Record<string, { image: string; photoCredit: string; scientificName: string }> = {
  big_onion: {
    image: "https://images.unsplash.com/photo-1600807644626-fb3c8c8ba40d?auto=format&fit=crop&w=800&q=80",
    photoCredit: "Mufid Majnun",
    scientificName: "Allium cepa",
  },
  chilli: {
    image: "https://images.unsplash.com/photo-1546860255-95536c19724e?auto=format&fit=crop&w=800&q=80",
    photoCredit: "Shane Kong",
    scientificName: "Capsicum annuum",
  },
  green_gram: {
    image: "https://images.unsplash.com/photo-1719846923269-6fdf75444cb8?auto=format&fit=crop&w=800&q=80",
    photoCredit: "Hannah Shedrow",
    scientificName: "Vigna radiata",
  },
  maize: {
    image: "https://images.unsplash.com/photo-1551754655-cd27e38d2076?auto=format&fit=crop&w=800&q=80",
    photoCredit: "Wouter Supardi",
    scientificName: "Zea mays",
  },
}

export function mapApiCropToCropItem(raw: any, _landAcres: number): CropItem {
  const localized = (text: string): LocalizedString => ({ en: text, si: text, ta: text })
  const unavailable = { en: "Unavailable", si: "??? ?? ?????", ta: "?????????????" }
  const finite = (value: unknown): number | null =>
    typeof value === "number" && Number.isFinite(value) ? value : null
  const cropId = String(raw.crop_id || "").toLowerCase()
  const nameEn = String(raw.crop_name || cropId.replace(/_/g, " "))
  const profit = raw.expected_net_profit_per_acre
  const minProfit = finite(profit?.p10_rs_per_acre)
  const maxProfit = finite(profit?.p90_rs_per_acre)
  const band = String(raw.spi_band_at_harvest || "unknown").toLowerCase()
  const spi = finite(raw.spi_ratio_at_harvest)
  const rawPrice = raw.price_forecast
  const priceForecast = rawPrice && [rawPrice.p10_rs_kg, rawPrice.p50_rs_kg, rawPrice.p90_rs_kg]
    .every((value: unknown) => finite(value) !== null)
    ? {
      p10: finite(rawPrice.p10_rs_kg)!, p50: finite(rawPrice.p50_rs_kg)!, p90: finite(rawPrice.p90_rs_kg)!,
      retailP10: finite(rawPrice.retail_p10_rs_kg), retailP50: finite(rawPrice.retail_p50_rs_kg), retailP90: finite(rawPrice.retail_p90_rs_kg),
      targetMonth: String(rawPrice.target_month || ""),
    }
    : null
  const monthlyPriceRanges12m = Array.isArray(raw.monthly_price_ranges_12m)
    ? raw.monthly_price_ranges_12m.filter((item: any) =>
      [item.p10_rs_kg, item.p50_rs_kg, item.p90_rs_kg].every((value: unknown) => finite(value) !== null))
      .map((item: any) => ({
        targetMonth: String(item.target_month || ""),
        p10: finite(item.p10_rs_kg)!, p50: finite(item.p50_rs_kg)!, p90: finite(item.p90_rs_kg)!,
        retailP10: finite(item.retail_p10_rs_kg), retailP50: finite(item.retail_p50_rs_kg), retailP90: finite(item.retail_p90_rs_kg),
      }))
    : []
  const risk: MarketRisk = spi === null ? "unknown" : band === "glut" ? "oversupply"
    : band === "shortage" ? "shortage" : band === "balanced" ? "balanced" : "unknown"
  const riskText = risk === "unknown" ? "Market forecast unavailable"
    : risk === "oversupply" ? "Oversupply risk ? planting paused"
    : risk === "shortage" ? "Estimated shortage ? prices are uncertain" : "Estimated balanced supply"
  const waterMm = finite(raw.water_need_mm_season)
  const waterNeed: 1 | 2 | 3 = waterMm !== null && waterMm <= 350 ? 1 : waterMm !== null && waterMm >= 600 ? 3 : 2
  const meta = CROP_IMAGE_MAP[cropId] || CROP_IMAGE_MAP[cropId === "chilli_green" ? "chilli" : cropId] || {
    image: "https://images.unsplash.com/photo-1592417817098-8f3d6ef23a41?auto=format&fit=crop&w=800&q=80",
    photoCredit: "Unsplash Contributor", scientificName: "",
  }
  const yieldPerHa = finite(raw.expected_yield_mt_ha)
  const cost = finite(raw.estimated_cost_per_acre_rs)
  const fit = finite(raw.fit_score)
  const confidence = String(raw.confidence_badge || "low").toLowerCase()
  return {
    id: cropId,
    name: { en: nameEn, si: raw.crop_name_si || nameEn, ta: raw.crop_name_ta || nameEn },
    scientificName: meta.scientificName, image: meta.image, photoCredit: meta.photoCredit,
    profitRange: { min: minProfit, max: maxProfit,
      formatted: minProfit === null || maxProfit === null ? unavailable
        : localized(`Rs ${Math.round(minProfit).toLocaleString()} ? ${Math.round(maxProfit).toLocaleString()} (wholesale scenario)`) },
    risk, spiScore: spi, priceForecast, monthlyPriceRanges12m,
    forecastLabel: typeof raw.forecast_label === "string" ? raw.forecast_label : null,
    perspectiveRisk: localized(riskText),
    waterNeed, waterLabel: waterMm === null ? unavailable : localized(`${waterMm} mm / season`),
    plantWindow: raw.planting_window ? localized(raw.planting_window) : unavailable,
    harvestWindow: raw.harvest_period ? localized(raw.harvest_period) : unavailable,
    maturityDays: finite(raw.growing_duration_days) ?? 0,
    fitBadge: raw.suitability_score_available === false ? localized("Fit not assessed")
      : fit === null ? unavailable : localized(`${Math.round(fit)}% ${raw.recommendation_level === "preliminary" ? "partial fit" : "agronomic match"}`),
    confidence: raw.forecast_unavailable_reason === "stale_observations" ? "Outdated"
      : confidence === "high" ? "High" : confidence === "medium" ? "Medium" : "Low",
    provenance: raw.source_note || "Estimate; source unavailable",
    fieldTip: localized([raw.message, ...(raw.suitability_reasons || []), ...(raw.forecast_assumptions || [])].filter(Boolean).join(". ") || "Further field information is needed"),
    soilRequirement: raw.soil_requirement ? localized(raw.soil_requirement) : unavailable,
    expectedYieldPerAcre: yieldPerHa === null ? unavailable : localized(`${Math.round(yieldPerHa * 1000 * 0.404686).toLocaleString()} kg / acre (catalog estimate)`),
    estimatedCostPerAcre: cost === null ? unavailable : localized(`Rs ${Math.round(cost).toLocaleString()} / acre (catalog estimate)`),
    plantingPaused: raw.status === "PAUSED",
    allocatedHa: finite(raw.allocated_ha),
    timeline: [],
  }
}

export class FarmerService {
  private profile: FarmerProfileData = createFarmerProfile()
  private reports: PlantingReportData[] = []
  private alerts: AlertItem[] = []
  private identityRequest: Promise<ServerIdentity> | null = null

  private loadIdentity(): Promise<ServerIdentity> {
    if (!this.identityRequest) this.identityRequest = fetchServerIdentity().finally(() => { this.identityRequest = null })
    return this.identityRequest
  }
  private listeners: Set<() => void> = new Set()

  subscribe(listener: () => void): () => void {
    this.listeners.add(listener)
    return () => {
      this.listeners.delete(listener)
    }
  }

  private notify() {
    this.listeners.forEach((listener) => {
      try {
        listener()
      } catch (e) {
        console.error("Listener notification error", e)
      }
    })
  }

  async getRecommendedCrops(district = this.profile.district, landSize = this.profile.totalLandAcres): Promise<CropItem[]> {
    try {
      const profile = await this.getProfile()
      if (!profile.farmerId) return []
      const top3Res = await fetchFarmerTop3({
        farmer_id: profile.farmerId || undefined,
        district: district || profile.district || undefined,
        land_ha: landSize > 0 ? landSize * 0.404686 : undefined,
        month: profile.plantingMonth ?? undefined,
        water_source: profile.waterSource ?? undefined,
        water_reliability: profile.waterReliability ?? undefined,
        conditions_confirmed: profile.conditionsConfirmed === true,
      })
      if (top3Res && Array.isArray(top3Res.top3)) {
        return top3Res.top3.filter((crop: any) => typeof crop?.crop_id === "string" && crop.crop_id.trim()).map((crop: any) => mapApiCropToCropItem(crop, landSize))
      }
    } catch (err) {
      console.warn("Could not load backend crop recommendations", err)
    }
    return []
  }

  async getAlerts(lang: "en" | "si" | "ta" = "si"): Promise<AlertItem[]> {
    try {
      const liveAlerts = await fetchAlerts()
      const records = Array.isArray(liveAlerts)
        ? liveAlerts
        : Array.isArray(liveAlerts?.alerts) ? liveAlerts.alerts : null
      if (!records) throw new Error("Alert response did not contain an alert collection.")
      const mapped: AlertItem[] = records.map((a: any) => {
        const alertId = typeof a.alert_id === "string" ? a.alert_id : typeof a.id === "string" ? a.id : ""
        if (!alertId) throw new Error("Alert response contains an item without an identifier.")
        const contact = a.officer_contact
        const officerContact = contact && typeof contact === "object"
          ? {
            name: typeof contact.name === "string" ? contact.name : undefined,
            role: typeof contact.role === "string" ? contact.role : undefined,
            phone: typeof contact.phone === "string" ? contact.phone : undefined,
            email: typeof contact.email === "string" ? contact.email : undefined,
            hours: typeof contact.hours === "string" ? contact.hours : undefined,
          }
          : undefined
        return {
          id: alertId,
          type: a.severity === "critical" ? "market" : a.type === "WEATHER_WARNING" ? "weather" : "officer",
          title: {
            en: a.type || "Market Advisory",
            si: a.type === "GLUT_WARNING" ? "අධික සැපයුම් අනතුරු ඇඟවීම" : "වෙළඳපල උපදෙස",
            ta: a.type === "GLUT_WARNING" ? "அதிகப்படியான வழங்கல் எச்சரிக்கை" : "சந்தை ஆலோசனை",
          },
          message: {
            en: a.message || "Alert details unavailable.",
            si: a.message || "දැනුම්දීමේ විස්තර ලබාගත නොහැක.",
            ta: a.message || "எச்சரிக்கை விவரங்கள் கிடைக்கவில்லை.",
          },
          timestamp: a.created_at ? new Date(a.created_at).toLocaleTimeString() : "Timestamp unavailable",
          isRead: Boolean(a.acknowledged),
          priority: a.severity === "critical" ? "high" : a.severity === "warning" ? "medium" : "low",
          officerContact,
        }
      })
      this.alerts = mapped
      return mapped
    } catch (error) {
      console.warn("Could not load backend farmer alerts", error)
    }
    return [...this.alerts]
  }

  async askOfficerInquiry(alertId: string, question: string): Promise<void> {
    const profile = await this.getProfile()
    if (!profile.farmerId) throw new Error("Backend farmer identity is unavailable.")
    if (!question.trim()) throw new Error("Enter a question before sending.")
    await askOfficerInquiryApi(alertId, question.trim(), profile.farmerId)
  }

  async markAlertRead(alertId: string): Promise<void> {
    this.alerts = this.alerts.map((alert) =>
      alert.id === alertId ? { ...alert, isRead: true } : alert,
    )
    this.notify()
  }

  async getProfile(): Promise<FarmerProfileData> {
    try {
      const identity = await this.loadIdentity()
      const farmerId = identity.farmerId || ""
      if (farmerId !== this.profile.farmerId) {
        this.profile = createFarmerProfile()
        this.reports = []
        this.alerts = []
      }
      this.profile = { ...this.profile, farmerId, name: identity.name, district: identity.district || this.profile.district }
    } catch (error) {
      this.profile = createFarmerProfile()
      console.warn("Backend farmer identity is unavailable", error)
    }
    return { ...this.profile }
  }

  async updateProfile(updates: Partial<FarmerProfileData>): Promise<FarmerProfileData> {
    // Local form edits must never assign a backend identity.
    this.profile = { ...this.profile, ...updates, farmerId: this.profile.farmerId }
    this.notify()
    return { ...this.profile }
  }

  getReports(): PlantingReportData[] {
    return [...this.reports]
  }

  async getLatestReport(): Promise<PlantingReportData | undefined> {
    return this.reports[0]
  }

  async submitPlantingReport(reportData: {
    cropId: string
    areaAcres: number
    plantingDate: string
    irrigationType: "Rainfed" | "Minor Tank" | "Major Irrigation" | "Agro-well"
    seedSource: "Certified DOA Seed" | "Farmer Saved Seed" | "Registered Private"
    recommendedCropId?: string
    followedRecommendation?: "yes" | "no"
    reason?: string
  }): Promise<{ success: true; report: PlantingReportData }> {
    const profile = await this.getProfile()
    if (!profile.farmerId) throw new Error("The backend has not provided a farmer identifier. The report was not submitted.")
    const rawCropId = reportData.cropId.replace(/^crop-/, "")
    if (!rawCropId) throw new Error("Select a crop returned by the backend.")
    const areaHa = Number((reportData.areaAcres * 0.404686).toFixed(2))
    const response = await submitPlantingReportApi({
      crop_id: rawCropId,
      season: getSriLankaSeason(reportData.plantingDate),
      planned_area_ha: areaHa,
      actual_area_ha: areaHa,
      consent_given: this.profile.pseudonymousConsent,
      pseudonymous_id: profile.farmerId,
      planting_date: reportData.plantingDate,
      district: profile.district,
      irrigation_type: reportData.irrigationType.toLowerCase().replace(/ /g, "_").replace("-", "_"),
      recommended_crop_shown: reportData.recommendedCropId,
      followed_recommendation: reportData.followedRecommendation,
      reason: reportData.reason,
      notes: `Seed source: ${reportData.seedSource}`,
    })
    const cropName = rawCropId.replace(/_/g, " ")
    const report: PlantingReportData = {
      id: response.report_id,
      receiptHash: response.receipt_hash,
      status: "verified",
      cropId: rawCropId,
      cropName: { en: cropName, si: cropName, ta: cropName },
      district: profile.district,
      areaAcres: reportData.areaAcres,
      plantingDate: reportData.plantingDate,
      irrigationType: reportData.irrigationType,
      seedSource: reportData.seedSource,
      timestamp: response.timestamp || new Date().toISOString(),
    }
    this.reports.unshift(report)
    this.notify()
    return { success: true, report }
  }

  async submitHarvestReport(harvestData: {
    cropId: string
    areaHarvestedHa: number
    harvestQuantityKg: number
    lossKg?: number
    quantitySoldKg?: number
    quantityStoredKg?: number
    salePriceRsKg?: number
    saleChannel?: string
    season?: string
  }): Promise<{ success: boolean; harvestId?: string }> {
    const rawCropId = harvestData.cropId.replace(/^crop-/, "")
    try {
      const profile = await this.getProfile()
      if (!profile.farmerId) throw new Error("Backend farmer identity is unavailable.")
      const res = await submitHarvestReportApi({
        crop_id: rawCropId,
        season: harvestData.season || getSriLankaSeason(),
        area_harvested_ha: harvestData.areaHarvestedHa,
        harvest_quantity_kg: harvestData.harvestQuantityKg,
        loss_kg: harvestData.lossKg || 0,
        quantity_sold_kg: harvestData.quantitySoldKg || 0,
        quantity_stored_kg: harvestData.quantityStoredKg || 0,
        sale_price_rs_kg: harvestData.salePriceRsKg,
        sale_channel: harvestData.saleChannel,
        pseudonymous_id: profile.farmerId,
      })
      if (res && res.harvest_id) {
        return { success: true, harvestId: res.harvest_id }
      }
    } catch (err) {
      console.warn("Harvest report submission failed", err)
    }
    return { success: false }
  }

  getExtraReportedHectares(cropSearch: string): number {
    return this.reports
      .filter((r) => {
        const en = r.cropName.en.toLowerCase()
        return en.includes(cropSearch.toLowerCase()) || r.cropId.includes(cropSearch.toLowerCase())
      })
      .reduce((sum, r) => sum + r.areaAcres * 0.404686, 0)
  }
}

export const farmerService = new FarmerService()
