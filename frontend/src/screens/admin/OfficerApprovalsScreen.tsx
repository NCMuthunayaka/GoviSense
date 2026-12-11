import { useCallback, useEffect, useState } from "react"

import {
  approveOfficerRegistration,
  fetchPendingOfficerRegistrations,
  type PendingOfficerRegistration,
} from "../../api"

export function OfficerApprovalsScreen() {
  const [registrations, setRegistrations] =
    useState<PendingOfficerRegistration[]>([])

  const [loading, setLoading] = useState(true)

  const [busyUsername, setBusyUsername] = useState<string | null>(null)

  const [error, setError] = useState<string | null>(null)

  const loadRegistrations = useCallback(async () => {
    setLoading(true)

    setError(null)

    try {
      setRegistrations(await fetchPendingOfficerRegistrations())
    } catch (loadError) {
      setError(
        loadError instanceof Error
          ? loadError.message
          : "Could not load officer registrations.",
      )
    } finally {
      setLoading(false)
    }
  }, [])

  useEffect(() => {
    void loadRegistrations()
  }, [loadRegistrations])

  const handleApproval = async (username: string) => {
    setBusyUsername(username)

    setError(null)

    try {
      await approveOfficerRegistration(username)

      await loadRegistrations()
    } catch (approvalError) {
      setError(
        approvalError instanceof Error
          ? approvalError.message
          : "Could not send the verification code.",
      )
    } finally {
      setBusyUsername(null)
    }
  }

  return (
    <section className="screen-stack" aria-labelledby="officer-approvals-title">
      <header className="page-heading">
        <div>
          <span className="eyebrow">ADMINISTRATION</span>
          <h1 id="officer-approvals-title">Officer registrations</h1>
          <p>
            Review new officer accounts. Approval emails a one-time verification
            code.
          </p>
        </div>
        <button
          type="button"
          className="button button--secondary"
          onClick={() => void loadRegistrations()}
          disabled={loading}
        >
          Refresh
        </button>
      </header>

      {error && (
        <div className="alert-banner" role="alert">
          {error}
        </div>
      )}

      <div className="panel" style={{ padding: 20 }}>
        {loading ? (
          <p role="status">Loading officer registrations...</p>
        ) : registrations.length === 0 ? (
          <p>
            No officer registrations are waiting for approval or email
            verification.
          </p>
        ) : (
          <div style={{ display: "grid", gap: 12 }}>
            {registrations.map((registration) => (
              <article
                key={registration.username}
                style={{
                  display: "flex",

                  flexWrap: "wrap",

                  alignItems: "center",

                  justifyContent: "space-between",

                  gap: 16,

                  padding: 16,

                  border: "1px solid var(--line, #dce5df)",

                  borderRadius: 12,
                }}
              >
                <div>
                  <h2 style={{ margin: 0, fontSize: 16 }}>
                    {registration.full_name || registration.username}
                  </h2>
                  <p style={{ margin: "5px 0", color: "var(--ink-muted)" }}>
                    {registration.email}
                  </p>
                  <small>
                    {registration.district || "District unavailable"} ·{" "}
                    {registration.approved
                      ? "Approved; verification pending"
                      : "Awaiting admin approval"}
                  </small>
                </div>
                <button
                  type="button"
                  className="button button--primary"
                  disabled={busyUsername !== null}
                  onClick={() => void handleApproval(registration.username)}
                >
                  {busyUsername === registration.username
                    ? "Sending..."
                    : registration.approved
                      ? "Resend verification code"
                      : "Approve and send code"}
                </button>
              </article>
            ))}
          </div>
        )}
      </div>
    </section>
  )
}
