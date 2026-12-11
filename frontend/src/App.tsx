import { useState, useEffect, useCallback } from "react"
import type { View } from "./types"
import { OfficerScreen } from "./screens/officer/OfficerScreen"
import { FarmerScreen } from "./screens/farmer/FarmerScreen"
import { LoginScreen } from "./screens/officer/LoginScreen"
import {
  AUTH_EXPIRED_EVENT,
  clearAuthSession,
  getStoredAuthToken,
  getStoredAuthUser,
  isJwtExpired,
  logoutUser,
  validateAuthSession,
  type AuthUser,
} from "./api"

type AuthStatus = "checking" | "authenticated" | "unauthenticated"

export default function App() {
  const [authStatus, setAuthStatus] = useState<AuthStatus>(() => {
    const token = getStoredAuthToken()
    const storedUser = getStoredAuthUser()
    if (
      !token ||
      !storedUser ||
      (storedUser.role !== "Officer" && storedUser.role !== "Admin") ||
      isJwtExpired(token)
    ) {
      clearAuthSession()
      return "unauthenticated"
    }
    return "checking"
  })
  const [authUser, setAuthUser] = useState<AuthUser | null>(() => {
    const token = getStoredAuthToken()
    const storedUser = getStoredAuthUser()
    if (
      !token ||
      !storedUser ||
      (storedUser.role !== "Officer" && storedUser.role !== "Admin") ||
      isJwtExpired(token)
    ) {
      return null
    }
    return storedUser
  })
  const [view, setView] = useState<View>(() => {
    if (typeof window !== "undefined") {
      const params = new URLSearchParams(window.location.search)
      const v = params.get("view")
      if (v === "farmer" || window.location.pathname.includes("/farmer")) return "farmer"
      if (v === "admin" || window.location.pathname.includes("/admin")) return "admin"
      if (v === "officer" || window.location.pathname.includes("/officer")) return "officer"
    }
    return "officer"
  })

  const handleSetView = useCallback((newView: View) => {
    setView(newView)
    if (typeof window !== "undefined") {
      const url = new URL(window.location.href)
      url.searchParams.set("view", newView)
      window.history.pushState({}, "", url)
    }
  }, [])

  useEffect(() => {
    if (authStatus !== "checking") return
    let active = true
    validateAuthSession().then((verifiedUser) => {
      if (!active) return
      if (!verifiedUser) {
        setAuthUser(null)
        setAuthStatus("unauthenticated")
        return
      }
      setAuthUser(verifiedUser)
      setAuthStatus("authenticated")
      if (verifiedUser.role === "Admin" && view !== "admin" && view !== "farmer") {
        handleSetView("admin")
      } else if (verifiedUser.role === "Officer" && view === "admin") {
        handleSetView("officer")
      }
    })
    return () => {
      active = false
    }
  }, [authStatus, handleSetView, view])

  useEffect(() => {
    const handleAuthExpired = () => {
      setAuthUser(null)
      setAuthStatus("unauthenticated")
    }
    window.addEventListener(AUTH_EXPIRED_EVENT, handleAuthExpired)
    return () => window.removeEventListener(AUTH_EXPIRED_EVENT, handleAuthExpired)
  }, [])

  const handleLogout = useCallback(async () => {
    await logoutUser()
    setAuthUser(null)
    setAuthStatus("unauthenticated")
    if (typeof window !== "undefined") {
      const url = new URL(window.location.href)
      url.searchParams.delete("view")
      window.history.replaceState({}, "", url.pathname + url.search)
    }
  }, [])

  const [isOnline, setIsOnline] = useState<boolean>(() => {
    return typeof navigator !== "undefined" ? navigator.onLine : true
  })

  useEffect(() => {
    const handleOnline = () => setIsOnline(true)
    const handleOffline = () => setIsOnline(false)
    window.addEventListener("online", handleOnline)
    window.addEventListener("offline", handleOffline)
    return () => {
      window.removeEventListener("online", handleOnline)
      window.removeEventListener("offline", handleOffline)
    }
  }, [])

  if (authStatus === "checking") {
    return (
      <div className="auth-gate" style={{ minHeight: "100vh", display: "grid", placeItems: "center" }}>
        <p role="status" style={{ color: "var(--ink-muted)", fontSize: "14px" }}>
          Verifying session...
        </p>
      </div>
    )
  }

  if (authStatus !== "authenticated" || !authUser) {
    return (
      <div className="auth-gate">
        <LoginScreen
          onLogin={(role, user) => {
            if (user) setAuthUser(user)
            else setAuthUser(getStoredAuthUser())
            setAuthStatus("authenticated")
            handleSetView(role === "Admin" ? "admin" : "officer")
          }}
        />
      </div>
    )
  }

  return (
    <div className="app-shell">
      {!isOnline && (
        <div
          id="offline-banner"
          role="status"
          aria-live="polite"
          className="bg-amber-600/95 text-white text-xs md:text-sm font-medium px-4 py-2 flex items-center justify-between border-b border-amber-500 shadow-sm z-50 sticky top-0"
        >
          <div className="flex items-center gap-2">
            <span className="w-2 h-2 rounded-full bg-amber-200 animate-pulse" />
            <span>
              <strong>Offline Mode Active</strong> — Reconnect to load the latest server data. Requests may fail while you are offline.
            </span>
          </div>
          <span className="text-[11px] opacity-85 uppercase tracking-wider font-semibold">PWA Field Mode</span>
        </div>
      )}
      {view === "officer" && (
        <OfficerScreen
          key="officer"
          view={view}
          setView={handleSetView}
          initialRole={authUser.role === "Admin" ? "Admin" : "Officer"}
          initialPage={authUser.role === "Admin" ? "Officer approvals" : "Overview"}
          authenticatedUser={authUser}
          onLogout={handleLogout}
        />
      )}
      {view === "admin" && (
        <OfficerScreen
          key="admin"
          view={view}
          setView={handleSetView}
          initialRole="Admin"
          initialPage="Officer approvals"
          authenticatedUser={authUser}
          onLogout={handleLogout}
        />
      )}
      {view === "farmer" && (
        <FarmerScreen
          view={view}
          setView={handleSetView}
        />
      )}
    </div>
  )
}
