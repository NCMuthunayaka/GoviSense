ALTER TABLE user_security_state
    ADD COLUMN IF NOT EXISTS password_reset_otp_hash VARCHAR(64);

ALTER TABLE user_security_state
    ADD COLUMN IF NOT EXISTS password_reset_otp_expires_at TIMESTAMPTZ;

ALTER TABLE user_security_state
    ADD COLUMN IF NOT EXISTS password_reset_otp_attempts INTEGER NOT NULL DEFAULT 0;
