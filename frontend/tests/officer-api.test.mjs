import assert from "node:assert/strict"
import { test, after } from "node:test"
import { readFileSync, writeFileSync, unlinkSync } from "node:fs"
import { randomUUID } from "node:crypto"
import { fileURLToPath } from "node:url"
import ts from "typescript"

// Execute the production client with TypeScript's installed compiler. No test
// framework or browser package is needed for these transport regression cases.
const source = readFileSync(new URL("../src/api.ts", import.meta.url), "utf8")
const compiled = ts.transpileModule(source, {
  compilerOptions: {
    module: ts.ModuleKind.ESNext,
    target: ts.ScriptTarget.ES2022,
  },
}).outputText
const moduleUrl = new URL(
  `../node_modules/.officer-api-test-${randomUUID()}.mjs`,
  import.meta.url,
)
writeFileSync(moduleUrl, compiled)
after(() => unlinkSync(fileURLToPath(moduleUrl)))
const originalFetch = globalThis.fetch
after(() => {
  globalThis.fetch = originalFetch
  delete globalThis.window
  delete globalThis.localStorage
  delete globalThis.sessionStorage
})

globalThis.window = { location: { origin: "https://dashboard.example.test" } }
globalThis.localStorage = {
  getItem: (key) => (key === "govisense_auth_token" ? "fixture-token" : null),
}
globalThis.sessionStorage = { getItem: () => null }
const api = await import(moduleUrl.href)
const seasonSource = readFileSync(new URL("../src/utils/sriLankaSeason.ts", import.meta.url), "utf8")
const seasonCompiled = ts.transpileModule(seasonSource, {
  compilerOptions: { module: ts.ModuleKind.ESNext, target: ts.ScriptTarget.ES2022 },
}).outputText
const seasonModuleUrl = `data:text/javascript;base64,${Buffer.from(seasonCompiled).toString("base64")}`
const seasonApi = await import(seasonModuleUrl)
const serviceUrl = new URL(`../node_modules/.farmer-service-test-${randomUUID()}.mjs`, import.meta.url)
const serviceSource = ts.transpileModule(readFileSync(new URL("../src/services/farmerService.ts", import.meta.url), "utf8"), {
  compilerOptions: { module: ts.ModuleKind.ESNext, target: ts.ScriptTarget.ES2022 },
}).outputText
  .replace('from "../api"', `from "${moduleUrl.href}"`)
  .replace('from "../utils/sriLankaSeason"', `from "${seasonModuleUrl}"`)
writeFileSync(serviceUrl, serviceSource)
after(() => unlinkSync(fileURLToPath(serviceUrl)))
const { FarmerService } = await import(serviceUrl.href)

test("planting season follows the supplied Sri Lankan planting date", () => {
  assert.equal(seasonApi.getSriLankaSeason("2026-02-01"), "Maha 2025/2026")
  assert.equal(seasonApi.getSriLankaSeason("2026-03-01"), "Yala 2026")
  assert.equal(seasonApi.getSriLankaSeason("2026-09-01"), "Maha 2026/2027")
  assert.throws(() => seasonApi.getSriLankaSeason("2026-02-30"), /invalid/i)
})

test("support contact is read from the backend status endpoint", async () => {
  globalThis.fetch = async (input) => {
    assert.equal(new URL(input).pathname, "/api/app/status")
    return Response.json({ support: { phone: "+94 11 123 4567", email: "help@example.test", hours: "Weekdays" } })
  }
  assert.deepEqual(await api.fetchSupportContact(), {
    phone: "+94 11 123 4567",
    email: "help@example.test",
    hours: "Weekdays",
  })
})

test("officer registration uses its username email and returns pending without saving a session", async () => {
  globalThis.fetch = async (input, options) => {
    assert.equal(new URL(input).pathname, "/api/auth/register")
    const body = JSON.parse(options.body)
    assert.equal(body.username, "contact@example.test")
    assert.equal(Object.hasOwn(body, "email"), false)
    return Response.json({
      status: "pending_admin_approval",
      message: "Waiting for administrator approval.",
    }, { status: 201 })
  }
  const result = await api.registerUser({
    full_name: "New Officer",
    role: "officer",
    district: "Anuradhapura",
    username: "contact@example.test",
    password: "secure-password",
  })
  assert.equal(result.success, true)
  assert.equal(result.pending, true)
  assert.equal(result.user, undefined)
})

test("officer code verification and admin approval use protected auth routes", async () => {
  globalThis.fetch = async (input, options) => {
    const url = new URL(input)
    if (url.pathname === "/api/auth/officer-registration/verify") {
      assert.equal(options.headers.Authorization, undefined)
      assert.deepEqual(JSON.parse(options.body), {
        email: "contact@example.test",
        code: "012345",
      })
      return Response.json({ status: "verified" })
    }
    assert.equal(options.headers.Authorization, "Bearer fixture-token")
    if (url.pathname === "/api/auth/admin/officers/pending") {
      return Response.json([])
    }
    if (url.pathname === "/api/auth/admin/officers/new.officer/approve") {
      assert.equal(options.method, "POST")
      return Response.json({ status: "code_sent" })
    }
    throw new Error(`Unexpected request: ${url.pathname}`)
  }
  await api.verifyOfficerRegistration("contact@example.test", "012345")
  assert.deepEqual(await api.fetchPendingOfficerRegistrations(), [])
  await api.approveOfficerRegistration("new.officer")
})

test("password recovery uses the email OTP flow without an authenticated session", async () => {
  const requests = []
  globalThis.fetch = async (input, options) => {
    const url = new URL(input)
    const body = JSON.parse(options.body)
    requests.push({ path: url.pathname, body, authorization: options.headers.Authorization })
    if (url.pathname === "/api/auth/forgot-password") {
      return Response.json({ status: "RESET_REQUESTED", expires_in_seconds: 300 })
    }
    if (url.pathname === "/api/auth/verify-password-reset-otp") {
      return Response.json({
        status: "OTP_VERIFIED",
        reset_token: "short-lived-reset-grant",
        expires_in_seconds: 300,
      })
    }
    if (url.pathname === "/api/auth/reset-password") {
      return Response.json({ status: "PASSWORD_RESET" })
    }
    throw new Error(`Unexpected request: ${url.pathname}`)
  }

  await api.requestPasswordReset(" person@example.test ")
  const resetToken = await api.verifyPasswordResetOtp("person@example.test", "012345")
  await api.resetPassword(resetToken, "NewPassword123!", "NewPassword123!")

  assert.deepEqual(requests, [
    {
      path: "/api/auth/forgot-password",
      body: { email: "person@example.test" },
      authorization: undefined,
    },
    {
      path: "/api/auth/verify-password-reset-otp",
      body: { email: "person@example.test", otp: "012345" },
      authorization: undefined,
    },
    {
      path: "/api/auth/reset-password",
      body: {
        token: "short-lived-reset-grant",
        new_password: "NewPassword123!",
        confirm_password: "NewPassword123!",
      },
      authorization: undefined,
    },
  ])
})

test("planting report crop options come from the backend catalog", async () => {
  const crops = [{
    crop_id: "tomato",
    crop_name: "Tomato",
    crop_name_si: "තක්කාලි",
    crop_name_ta: "தக்காளி",
    planting_months: [3, 4, 5],
    duration_months: 4,
  }]
  globalThis.fetch = async (input) => {
    assert.equal(new URL(input).pathname, "/api/farmer/crops")
    return Response.json({ crops, data_available: true, is_demo: false })
  }
  assert.deepEqual(await api.fetchFarmerCropCatalog(), crops)

  globalThis.fetch = async () => Response.json({ crops: "invalid" })
  await assert.rejects(() => api.fetchFarmerCropCatalog(), /Invalid farmer crop catalog/)
})

test("farmer inquiries use the backend alert route and require a confirmed response", async () => {
  globalThis.fetch = async (input, options) => {
    assert.equal(new URL(input).pathname, "/api/alerts/alert-1/ask")
    assert.equal(options.method, "POST")
    assert.deepEqual(JSON.parse(options.body), { question: "Can I store this crop?", farmer_id: "farmer-1" })
    return Response.json({ status: "SUBMITTED", alert_id: "alert-1" })
  }
  await api.askOfficerInquiryApi("alert-1", "Can I store this crop?", "farmer-1")

  globalThis.fetch = async () => Response.json({ status: "ERROR", alert_id: "alert-1" })
  await assert.rejects(() => api.askOfficerInquiryApi("alert-1", "Question", "farmer-1"), /could not be confirmed/)
})

test("farmer alerts read the backend alert collection without inventing contact details", async () => {
  const service = new FarmerService()
  globalThis.fetch = async (input) => {
    assert.equal(new URL(input).pathname, "/api/alerts")
    return Response.json({
      alerts: [{ alert_id: "alert-1", type: "GLUT_WARNING", message: "Supply is high", severity: "warning" }],
    })
  }
  const alerts = await service.getAlerts()
  assert.equal(alerts.length, 1)
  assert.equal(alerts[0].id, "alert-1")
  assert.equal(alerts[0].officerContact, undefined)

  globalThis.fetch = async () => Response.json({ alerts: [] })
  assert.deepEqual(await service.getAlerts(), [])
})

test("farmer service submits alert inquiries only with backend identity", async () => {
  const service = new FarmerService()
  const paths = []
  globalThis.fetch = async (input) => {
    const url = new URL(input)
    paths.push(url.pathname)
    if (url.pathname === "/api/auth/me") return Response.json({ role: "farmer", pseudonymous_id: "server-farmer" })
    return Response.json({ status: "SUBMITTED", alert_id: "alert-1" })
  }
  await service.askOfficerInquiry("alert-1", "What should I do?")
  assert.deepEqual(paths, ["/api/auth/me", "/api/alerts/alert-1/ask"])
})

test("dashboard queries use the same origin, stored token, and actual filters", async () => {
  const calls = []
  globalThis.fetch = async (input, options) => {
    const url = new URL(input)
    calls.push({ url, options })
    const bodies = {
      "/api/forecasts/latest": { crops: {} },
      "/api/forecasts/price-outlook": { crops: {} },
      "/api/forecasts/gap-timeline": { timelines: [] },
      "/api/history/decisions": [],
      "/api/adoption/summary": { data_available: false },
      "/api/simulation/adoption": { scenarios: [] },
      "/api/feedback/ground-reports": { ground_reports: [] },
      "/api/catalogue": [],
      "/api/feedback/planting-reports": [],
    }
    assert.ok(Object.hasOwn(bodies, url.pathname), url.pathname)
    return Response.json(bodies[url.pathname])
  }
  await api.fetchLatestForecasts("chilli")
  await api.fetchPriceOutlook("chilli")
  await api.fetchGapTimeline("chilli", "Yala 2026", 9)
  assert.deepEqual(
    await api.fetchDecisionHistory("Red onion", "Yala 2026", 12),
    { records: [], isLive: true },
  )
  assert.deepEqual(await api.fetchAdoptionSummary("chilli"), {
    data_available: false,
  })
  await api.fetchAdoptionSimulation("chilli")
  await api.fetchGroundReports("chilli", "Matale")
  assert.deepEqual(await api.fetchDataCatalogue(), [])
  assert.deepEqual(await api.fetchPlantingReports("Red onion"), {
    reports: [],
    isLive: true,
  })
  for (const { url, options } of calls) {
    assert.equal(url.origin, "https://dashboard.example.test")
    assert.equal(options.headers.Authorization, "Bearer fixture-token")
    assert.equal(options.method ?? "GET", "GET")
  }
  assert.equal(calls[0].url.searchParams.get("crop"), "chilli")
  assert.equal(calls[2].url.searchParams.get("season"), "Yala 2026")
  assert.equal(calls[2].url.searchParams.get("lead_weeks"), "9")
  assert.equal(calls[3].url.searchParams.get("crop_id"), "red_onion")
  assert.equal(calls[3].url.searchParams.get("limit"), "12")
  assert.equal(calls[5].url.searchParams.has("season_demand_mt"), false)
  assert.equal(calls[5].url.searchParams.has("uncoordinated_supply_mt"), false)
})

const reads = [
  "fetchLatestForecasts",
  "fetchPriceOutlook",
  "fetchGapTimeline",
  "fetchDecisionHistory",
  "fetchAdoptionSummary",
  "fetchAdoptionSimulation",
  "fetchGroundReports",
  "fetchDataCatalogue",
  "fetchPlantingReports",
]
for (const name of reads) {
  test(`${name}: a backend failure never returns bundled data`, async () => {
    globalThis.fetch = async () => new Response("unavailable", { status: 503 })
    await assert.rejects(() => api[name](), /HTTP 503/)
    globalThis.fetch = async () => {
      throw new TypeError("network unavailable")
    }
    await assert.rejects(() => api[name](), /network unavailable/)
  })
}

test("malformed JSON and invalid collections are explicit errors", async () => {
  globalThis.fetch = async () =>
    new Response("<html>proxy error</html>", { status: 200 })
  await assert.rejects(() => api.fetchLatestForecasts(), SyntaxError)
  globalThis.fetch = async () => Response.json({ crops: [] })
  await assert.rejects(() => api.fetchLatestForecasts(), /Invalid forecast/)
  globalThis.fetch = async () => Response.json({ timelines: "invalid" })
  await assert.rejects(() => api.fetchGapTimeline(), /Invalid gap/)
  globalThis.fetch = async () => Response.json({ records: "invalid" })
  await assert.rejects(() => api.fetchDecisionHistory(), /Invalid decision/)
  globalThis.fetch = async () => Response.json({})
  await assert.rejects(() => api.fetchDataCatalogue(), /Invalid catalogue/)
})

test("real response values are retained without inserting other crops", async () => {
  const crop = {
    crop: "potato",
    ai1_harvest_forecast: { point_forecast_mt: 0 },
  }
  globalThis.fetch = async () =>
    Response.json({ crops: { potato: crop }, data_available: true })
  const result = await api.fetchLatestForecasts()
  assert.deepEqual(result.crops, { potato: crop })
  assert.equal(result.isLive, true)
  assert.equal(result.crops.potato.ai1_harvest_forecast.point_forecast_mt, 0)
  assert.equal(result.crops.big_onion, undefined)
})

const decisionPayload = { crop_id: "big_onion", season: "Yala 2026", officer_id: "backend-officer", action_type: "STORE", quantity: 25, unit: "MT", rationale: "Test directive" }
const plantingPayload = { crop_id: "big_onion", season: "Yala 2026", planned_area_ha: 1, actual_area_ha: 1, consent_given: true, pseudonymous_id: "backend-farmer" }
const plantingInput = { cropId: "big_onion", areaAcres: 2, plantingDate: "2026-06-10", irrigationType: "Rainfed", seedSource: "Certified DOA Seed" }

test("the client preserves backend decision IDs, run IDs and hashes", async () => {
  const receipt = { status: "RECORDED", decision_id: "backend-decision", run_id: "backend-run", record_hash: "A".repeat(64) }
  globalThis.fetch = async (input, options) => {
    assert.equal(new URL(input).pathname, "/api/history/log-action")
    assert.equal(options.method, "POST")
    assert.equal(options.headers.Authorization, "Bearer fixture-token")
    assert.deepEqual(JSON.parse(options.body), decisionPayload)
    return Response.json(receipt)
  }
  assert.deepEqual(await api.logDecisionActionApi(decisionPayload), receipt)
})

for (const badReceipt of [
  { status: "ERROR", decision_id: "backend-decision", run_id: "backend-run", record_hash: "a".repeat(64) },
  { status: "RECORDED", run_id: "backend-run", record_hash: "a".repeat(64) },
  { status: "RECORDED", decision_id: "backend-decision", record_hash: "a".repeat(64) },
  { status: "RECORDED", decision_id: "backend-decision", run_id: "backend-run", record_hash: "not-a-hash" },
]) {
  test(`unconfirmed decision receipt cannot become a fabricated success: ${JSON.stringify(badReceipt)}`, async () => {
    globalThis.fetch = async () => Response.json(badReceipt)
    await assert.rejects(() => api.logDecisionActionApi(decisionPayload), /could not be confirmed/)
  })
}

test("mutations never convert HTTP or network failures into offline acceptance", async () => {
  for (const call of [() => api.logDecisionActionApi(decisionPayload), () => api.submitPlantingReportApi(plantingPayload), () => api.submitHarvestReportApi({ crop_id: "big_onion", season: "Yala 2026", pseudonymous_id: "backend-farmer", area_harvested_ha: 1, harvest_quantity_kg: 10 })]) {
    globalThis.fetch = async () => new Response("unavailable", { status: 503 })
    await assert.rejects(call, /HTTP 503/)
    globalThis.fetch = async () => { throw new TypeError("offline") }
    await assert.rejects(call, /offline/)
  }
})

test("backend domain identifiers are distinct from login/user identifiers", async () => {
  globalThis.fetch = async () => Response.json({ id: 42, username: "login-user", role: "farmer" })
  assert.equal((await api.fetchServerIdentity()).farmerId, null)
  globalThis.fetch = async () => Response.json({ role: "farmer", pseudonymous_id: "actual-farmer-id", officer_id: "wrong-role-id" })
  assert.deepEqual(await api.fetchServerIdentity(), { farmerId: "actual-farmer-id", officerId: null, name: "", district: "" })
  globalThis.fetch = async () => Response.json({ user: { role: "officer", officer_id: "actual-officer-id", pseudonymous_id: "wrong-role-id" } })
  assert.equal((await api.fetchServerIdentity()).officerId, "actual-officer-id")
  assert.equal((await api.fetchServerIdentity()).farmerId, null)
})

test("a missing farmer ID is omitted instead of generated in recommendations", async () => {
  globalThis.fetch = async (input) => {
    const params = new URL(input).searchParams
    for (const key of ["farmer_id", "soil_ph", "land_ha", "district", "zone", "is_rainfed", "planting_month"]) {
      assert.equal(params.has(key), false, `${key} must remain unknown`)
    }
    assert.equal(params.get("conditions_confirmed"), "false")
    return Response.json({ top3: [] })
  }
  await api.fetchFarmerTop3({})
})

test("planting reports use only the returned report ID and checksum", async () => {
  const service = new FarmerService()
  const writes = []
  globalThis.fetch = async (input, options) => {
    if (new URL(input).pathname === "/api/auth/me") return Response.json({ role: "farmer", pseudonymous_id: "server-farmer", district: "Matale" })
    writes.push(JSON.parse(options.body))
    return Response.json({ status: "ACCEPTED", report_id: "server-report", receipt_hash: "b".repeat(64) })
  }
  await service.getProfile()
  await service.updateProfile({ pseudonymousConsent: true, farmerId: "forged-local-id" })
  const result = await service.submitPlantingReport(plantingInput)
  assert.equal(writes[0].pseudonymous_id, "server-farmer")
  assert.equal(writes[0].consent_given, true)
  assert.equal(writes[0].season, "Yala 2026")
  assert.equal(result.report.id, "server-report")
  assert.equal(result.report.receiptHash, "b".repeat(64))
  assert.equal(result.report.status, "verified")
  assert.equal(service.getReports().length, 1)
})

test("missing identity prevents a report POST and local report fabrication", async () => {
  const service = new FarmerService()
  let writes = 0
  globalThis.fetch = async (_input, options) => {
    if (options.method === "POST") writes++
    return Response.json({ id: 42, role: "farmer" })
  }
  await assert.rejects(() => service.submitPlantingReport(plantingInput), /has not provided a farmer identifier/)
  assert.equal(writes, 0)
  assert.deepEqual(service.getReports(), [])
})

for (const receipt of [
  { status: "ACCEPTED", report_id: "server-report" },
  { status: "ACCEPTED", report_id: "server-report", receipt_hash: "REC-server-report" },
  { status: "ACCEPTED_OFFLINE", report_id: "server-report", receipt_hash: "a".repeat(64) },
]) {
  test("malformed or offline receipts do not create a report", async () => {
    const service = new FarmerService()
    globalThis.fetch = async (input) => Response.json(new URL(input).pathname === "/api/auth/me" ? { role: "farmer", farmer_id: "server-farmer" } : receipt)
    await assert.rejects(() => service.submitPlantingReport(plantingInput), /could not be confirmed/)
    assert.deepEqual(service.getReports(), [])
  })
}

test("history never fabricates a missing ID or checksum", async () => {
  globalThis.fetch = async () => Response.json([{ crop_id: "big_onion" }])
  await assert.rejects(() => api.fetchDecisionHistory(), /Invalid decision/)
  const row = { decision_id: "server-decision", timestamp: "2026-11-10T00:00:00Z", crop_id: "big_onion", action_type: "STORE", assumptions: {} }
  assert.equal(api.mapApiRecordToPolicyDecision(row).sha256Hash, "")
  assert.equal(api.mapApiRecordToPolicyDecision({ ...row, hash: "d".repeat(64) }).sha256Hash, "d".repeat(64))
  assert.equal(api.mapApiRecordToPolicyDecision(row).id, "server-decision")
})

test("harvest IDs come from accepted backend responses", async () => {
  const payload = { crop_id: "big_onion", pseudonymous_id: "backend-farmer", season: "Yala 2026", area_harvested_ha: 1, harvest_quantity_kg: 10 }
  globalThis.fetch = async (_input, options) => {
    const body = JSON.parse(options.body)
    assert.equal(body.pseudonymous_id, "backend-farmer")
    assert.equal(body.season, "Yala 2026")
    return Response.json({ status: "ACCEPTED", harvest_id: "backend-harvest" })
  }
  assert.equal((await api.submitHarvestReportApi(payload)).harvest_id, "backend-harvest")
  globalThis.fetch = async () => Response.json({ status: "ACCEPTED" })
  await assert.rejects(() => api.submitHarvestReportApi(payload), /could not be confirmed/)
})

test("web auth session validation rejects expired or unauthorized sessions and logout revokes tokens", async () => {
  const makeStorage = () => {
    const map = new Map()
    return {
      getItem: (k) => (map.has(k) ? map.get(k) : null),
      setItem: (k, v) => map.set(k, String(v)),
      removeItem: (k) => map.delete(k),
    }
  }
  const prevLocal = globalThis.localStorage
  const prevSession = globalThis.sessionStorage
  globalThis.localStorage = makeStorage()
  globalThis.sessionStorage = makeStorage()
  try {
    const makeJwt = (expSec) =>
      `hdr.${Buffer.from(JSON.stringify({ exp: expSec })).toString("base64url")}.sig`
    const expiredJwt = makeJwt(Math.floor(Date.now() / 1000) - 60)
    const validJwt = makeJwt(Math.floor(Date.now() / 1000) + 3600)

    assert.equal(api.isJwtExpired(expiredJwt), true)
    assert.equal(api.isJwtExpired(validJwt), false)

    // Expired JWT in localStorage is rejected and cleared immediately
    api.saveAuthSession(expiredJwt, {
      email: "officer@example.test",
      role: "Officer",
      name: "Officer",
      designation: "Officer",
      district: "Anuradhapura",
      officer_id: "OFF-1",
    }, true)
    let calledMe = false
    globalThis.fetch = async () => {
      calledMe = true
      return Response.json({ role: "officer" })
    }
    assert.equal(await api.validateAuthSession(), null)
    assert.equal(calledMe, false)
    assert.equal(api.getStoredAuthToken(), null)

    // Valid token rejected by /api/auth/me (401) is cleared
    api.saveAuthSession(validJwt, {
      email: "officer@example.test",
      role: "Officer",
      name: "Officer",
      designation: "Officer",
      district: "Anuradhapura",
      officer_id: "OFF-1",
    }, false, "refresh-1")
    globalThis.fetch = async () => new Response("unauthorized", { status: 401 })
    assert.equal(await api.validateAuthSession(), null)
    assert.equal(api.getStoredAuthToken(), null)

    // Valid token accepted by /api/auth/me returns verified user
    api.saveAuthSession(validJwt, {
      email: "admin@example.test",
      role: "Admin",
      name: "Old Name",
      designation: "Admin",
      district: "HQ",
      officer_id: "ADM-1",
    }, false, "refresh-2")
    globalThis.fetch = async (input) => {
      assert.equal(new URL(input).pathname, "/api/auth/me")
      return Response.json({
        username: "admin@example.test",
        role: "admin",
        full_name: "Verified Admin",
        district: "National / HQ",
      })
    }
    const verified = await api.validateAuthSession()
    assert.equal(verified?.role, "Admin")
    assert.equal(verified?.name, "Verified Admin")

    // Logout calls /api/auth/logout with bearer and refresh token, then clears storage
    let logoutCall = null
    globalThis.fetch = async (input, options) => {
      logoutCall = {
        path: new URL(input).pathname,
        auth: options.headers.Authorization,
        body: JSON.parse(options.body),
      }
      return Response.json({ status: "LOGGED_OUT" })
    }
    await api.logoutUser()
    assert.deepEqual(logoutCall, {
      path: "/api/auth/logout",
      auth: `Bearer ${validJwt}`,
      body: { refresh_token: "refresh-2" },
    })
    assert.equal(api.getStoredAuthToken(), null)
    assert.equal(api.getStoredAuthUser(), null)

    // loginUser defaults to sessionStorage (not localStorage)
    globalThis.fetch = async () =>
      Response.json({
        access_token: validJwt,
        refresh_token: "refresh-3",
        user: { username: "officer@example.test", full_name: "Nimal", role: "officer", district: "Anuradhapura" },
      })
    const res = await api.loginUser("officer@example.test", "secret", "Officer")
    assert.equal(res.success, true)
    assert.equal(res.user?.name, "Nimal")
    assert.equal(globalThis.sessionStorage.getItem(api.AUTH_TOKEN_KEY), validJwt)
    assert.equal(globalThis.localStorage.getItem(api.AUTH_TOKEN_KEY), null)
  } finally {
    globalThis.localStorage = prevLocal
    globalThis.sessionStorage = prevSession
  }
})
