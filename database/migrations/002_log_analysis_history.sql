CREATE TABLE log_analysis_history (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    tenant_id uuid NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
    created_by uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    source text NOT NULL,
    platform text NOT NULL CHECK (platform IN ('Windows', 'macOS', 'Unknown')),
    result jsonb NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    CHECK (jsonb_typeof(result) = 'object')
);

CREATE INDEX log_analysis_history_tenant_time_idx
    ON log_analysis_history (tenant_id, created_at DESC);

COMMENT ON TABLE log_analysis_history IS
    'Explicitly saved, normalized and redacted log-analysis findings only. Raw log contents must never be stored here.';