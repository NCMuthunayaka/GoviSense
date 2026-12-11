import { useState, type FormEvent } from "react"
import { Button } from "../../components/common"
import {
  requestPasswordReset,
  resetPassword,
  verifyPasswordResetOtp,
} from "../../api"

export function PasswordRecoveryDialog({
  initialEmail,
  onClose,
}: {
  initialEmail: string
  onClose: () => void
}) {
  const [step, setStep] = useState<"email" | "otp" | "password" | "done">("email")
  const [email, setEmail] = useState(initialEmail)
  const [otp, setOtp] = useState("")
  const [resetToken, setResetToken] = useState("")
  const [newPassword, setNewPassword] = useState("")
  const [confirmPassword, setConfirmPassword] = useState("")
  const [error, setError] = useState<string | null>(null)
  const [notice, setNotice] = useState<string | null>(null)
  const [isLoading, setIsLoading] = useState(false)

  const handleSubmit = async (event: FormEvent) => {
    event.preventDefault()
    setError(null)
    setNotice(null)
    setIsLoading(true)
    try {
      if (step === "email") {
        await requestPasswordReset(email)
        setStep("otp")
        setNotice("If an account exists for this email, a 6-digit code has been sent. It expires in 5 minutes.")
      } else if (step === "otp") {
        if (!/^\d{6}$/.test(otp.trim())) throw new Error("Enter the 6-digit code.")
        const token = await verifyPasswordResetOtp(email, otp)
        setResetToken(token)
        setStep("password")
        setNotice("Email code verified.")
      } else if (step === "password") {
        if (newPassword.length < 8) throw new Error("Password must be at least 8 characters.")
        if (newPassword !== confirmPassword) throw new Error("Passwords do not match.")
        if (!resetToken) throw new Error("Verify the email code before resetting your password.")
        await resetPassword(resetToken, newPassword, confirmPassword)
        setResetToken("")
        setStep("done")
      }
    } catch (requestError) {
      setError(requestError instanceof Error ? requestError.message : "Password recovery failed.")
    } finally {
      setIsLoading(false)
    }
  }

  const handleResend = async () => {
    setError(null)
    setNotice(null)
    setIsLoading(true)
    try {
      await requestPasswordReset(email)
      setOtp("")
      setNotice("If an account exists for this email, a new code has been sent.")
    } catch (requestError) {
      setError(requestError instanceof Error ? requestError.message : "Could not resend the code.")
    } finally {
      setIsLoading(false)
    }
  }

  return (
    <div className="password-recovery-backdrop" onMouseDown={(event) => {
      if (event.target === event.currentTarget && !isLoading) onClose()
    }}>
      <section
        className="password-recovery-dialog"
        role="dialog"
        aria-modal="true"
        aria-labelledby="password-recovery-title"
      >
        <button
          type="button"
          className="password-recovery-close"
          aria-label="Close password recovery"
          onClick={onClose}
          disabled={isLoading}
        >
          ×
        </button>
        <h2 id="password-recovery-title">
          {step === "done" ? "Password updated" : "Recover password"}
        </h2>
        <p>
          {step === "email" && "Enter the email address registered to your account."}
          {step === "otp" && "Enter the 6-digit code sent to your registered email."}
          {step === "password" && "Choose a new password and confirm it."}
          {step === "done" && "Your password has been changed. You can now sign in."}
        </p>
        {step !== "done" ? (
          <form onSubmit={handleSubmit}>
            {step === "email" && (
              <label className="login-field">
                <span>Registered email</span>
                <input
                  type="email"
                  required
                  autoComplete="email"
                  value={email}
                  onChange={(event) => setEmail(event.target.value)}
                />
              </label>
            )}
            {step === "otp" && (
              <label className="login-field">
                <span>6-digit code</span>
                <input
                  type="text"
                  inputMode="numeric"
                  pattern="[0-9]{6}"
                  maxLength={6}
                  required
                  autoComplete="one-time-code"
                  value={otp}
                  onChange={(event) => setOtp(event.target.value)}
                />
              </label>
            )}
            {step === "password" && (
              <>
                <label className="login-field">
                  <span>New password</span>
                  <input
                    type="password"
                    required
                    minLength={8}
                    autoComplete="new-password"
                    value={newPassword}
                    onChange={(event) => setNewPassword(event.target.value)}
                  />
                </label>
                <label className="login-field">
                  <span>Confirm new password</span>
                  <input
                    type="password"
                    required
                    minLength={8}
                    autoComplete="new-password"
                    value={confirmPassword}
                    onChange={(event) => setConfirmPassword(event.target.value)}
                  />
                </label>
              </>
            )}
            {notice && <p className="password-recovery-notice" role="status">{notice}</p>}
            {error && <p className="password-recovery-error" role="alert">{error}</p>}
            <Button type="submit" disabled={isLoading} loading={isLoading}>
              {step === "email" ? "Send code" : step === "otp" ? "Verify code" : "Reset password"}
            </Button>
          </form>
        ) : (
          <Button type="button" onClick={onClose}>Return to sign in</Button>
        )}
        {step === "otp" && (
          <button
            type="button"
            className="password-recovery-resend"
            onClick={handleResend}
            disabled={isLoading}
          >
            Resend code
          </button>
        )}
      </section>
    </div>
  )
}
