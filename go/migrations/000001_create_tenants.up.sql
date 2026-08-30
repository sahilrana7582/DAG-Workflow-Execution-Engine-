-- tenants
--
-- tenant_id always arrives from the JWT claim, never the request body (R12).
-- This table holds the per-tenant limits that R5 (fairness) and R6 (admission
-- control) need somewhere to live, and gives every other table a referent.

CREATE TABLE tenants (
    id                    uuid        PRIMARY KEY,
    name                  text        NOT NULL CHECK (length(name) BETWEEN 1 AND 255),

    -- R5 fair-queuing inputs. `weight` is the share this tenant gets when
    -- several tenants have ready work; `max_concurrent_tasks` is the hard cap
    -- enforced at claim time so one tenant cannot occupy every worker slot.
    weight                int         NOT NULL DEFAULT 1   CHECK (weight > 0),
    max_concurrent_tasks  int         NOT NULL DEFAULT 32  CHECK (max_concurrent_tasks > 0),

    -- R6 distributed token-bucket refill rate.
    rate_limit_per_sec    int         NOT NULL DEFAULT 100 CHECK (rate_limit_per_sec > 0),

    created_at            timestamptz NOT NULL DEFAULT now(),
    updated_at            timestamptz NOT NULL DEFAULT now()
);
