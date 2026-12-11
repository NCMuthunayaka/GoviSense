export type View = "officer" | "admin" | "farmer"
export type Language = "en" | "si" | "ta"
export type Risk = "shortage" | "balanced" | "oversupply"
export type Confidence = "High" | "Medium" | "Low" | "Outdated"
export type ScreenState = "ready" | "loading" | "empty" | "error"

export const cx = (...classes: Array<string | false | null | undefined>) =>
  classes.filter(Boolean).join(" ")

export interface GroundReport {
  id: string
  crop: string
  areaAcres: number
  areaHa: number
  date: string
  district: string
  timestamp: string
  status: "Verified" | "Pending" | "Independent choice"
  farmer: string
  pseudonymousId?: string
  recommended_crop?: string
  followed_recommendation?: "yes" | "no" | null
  reason?: string | null
}

export interface PolicyDecision {
  id: string
  runId?: string
  season?: string
  quantity?: number
  unit?: string
  date: string
  timestamp: string
  crop: string
  district: string
  modelVersion: string
  dataVersion: string
  assumptions: string
  leadTime: number | null
  action: string
  category: "Import quota" | "Storage buffer" | "Tariff adjustment" | "Price alert" | "Planting advisory" | "Other"
  officer: string
  designation: string
  status: "Active" | "Executed" | "Superseded" | "Not available"
  notes?: string
  confidence?: string
  sha256Hash: string
  impactEstimate?: string
}

export const OFFICER_NAV_ITEMS = [
  "Overview",
  "Supply pressure",
  "Gap & import timeline",
  "Price outlook",
  "Adoption tracker",
  "Decision history",
  "Data sources",
  "Model evaluation",
] as const

export type OfficerPage = typeof OFFICER_NAV_ITEMS[number] | "Settings" | "Login" | "Officer approvals"

export const MONTHS = [
  "Jan", "Feb", "Mar", "Apr", "May", "Jun",
  "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
] as const
