-- Old profiles remain unconfirmed: their values may be legacy client defaults.
ALTER TABLE farmer_profiles ADD COLUMN IF NOT EXISTS farm_conditions JSONB;
