-- tasks
--
-- Two invariants worth internalizing before touching this table:
--
--   * `fence` and `attempt` are separate counters and must stay that way.
--     A crash-reclaim bumps `fence` (invalidating the dead worker's writes) but
--     leaves `attempt` alone, so the outbound idempotency key derived from
--     (workflow_id, task_id, attempt) is unchanged and the downstream dedupes
--     the re-delivery. A genuine failure bumps `attempt`, producing a new key,
--     because that is a legitimately new call. Conflate them and you either
--     duplicate side effects or never retry. (R1, R4)
--
--   * Lease authority is Postgres time (now()), never the app clock. Replicas
--     skew; the database does not. The injectable clock (R9) is for backoff
--     computation and in-process scheduling, not for deciding lease validity.

CREATE TABLE tasks (
    id            uuid        PRIMARY KEY,
    workflow_id   uuid        NOT NULL REFERENCES workflows (id) ON DELETE CASCADE,

    -- Denormalized from workflows. The fair-claim query (R5) filters and groups
    -- by tenant on the hottest path in the system; making it join workflows to
    -- learn the tenant would put that join inside a SKIP LOCKED scan. Safe to
    -- denormalize because it is immutable after insert -- no update anomaly.
    tenant_id     uuid        NOT NULL REFERENCES tenants (id),

    name          text        NOT NULL CHECK (length(name) BETWEEN 1 AND 255),
    type          text        NOT NULL
                              CHECK (type IN ('http','delay','transform','branch','fanout')),

    status        text        NOT NULL DEFAULT 'PENDING'
                              CHECK (status IN ('PENDING','READY','LEASED','RUNNING',
                                                'RETRY_WAIT','SUCCEEDED','FAILED','SKIPPED')),

    config        jsonb       NOT NULL DEFAULT '{}'::jsonb,
    result        jsonb,
    error         jsonb,

    -- Retry accounting. attempt increments only on a real failure.
    attempt       int         NOT NULL DEFAULT 0 CHECK (attempt >= 0),
    max_attempts  int         NOT NULL DEFAULT 3 CHECK (max_attempts >= 1),

    -- The DAG edges. A plain text[] is fine through M1, where the scheduler
    -- loads the whole graph into memory. M2 normalizes this into a task_edges
    -- table so a distributed scheduler never has to hold the graph at all.
    depends_on    text[]      NOT NULL DEFAULT '{}',

    -- Set at insert to cardinality(depends_on). Decremented in the SAME
    -- transaction that marks an upstream task terminal; at zero the task flips
    -- to READY. This is what keeps readiness O(out-degree) per completion
    -- rather than a scan. SKIPPED must decrement too, or a branch's untaken
    -- path deadlocks whatever joins it.
    remaining_deps int        NOT NULL DEFAULT 0 CHECK (remaining_deps >= 0),

    -- --- lease + fencing (R1). Unused until M2; costs nothing to carry now. ---

    -- Monotonic, bumped on every successful claim. The worker carries the fence
    -- it claimed with, and every subsequent write is
    --     UPDATE ... WHERE id = $1 AND fence = $2
    -- Zero rows affected means the lease was lost: abandon, do not write.
    fence            bigint      NOT NULL DEFAULT 0 CHECK (fence >= 0),
    lease_owner      text,
    lease_expires_at timestamptz,

    -- When this task first becomes eligible to claim. This one column is how
    -- `delay` and RETRY_WAIT share a single mechanism: neither holds a
    -- goroutine, both just push scheduled_at into the future and let the claim
    -- query's `scheduled_at <= now()` filter do the waiting.
    scheduled_at  timestamptz NOT NULL DEFAULT now(),

    created_at    timestamptz NOT NULL DEFAULT now(),
    started_at    timestamptz,
    finished_at   timestamptz,

    -- Tasks are referenced by name within a workflow -- that is what depends_on
    -- holds -- so the name must be unique there.
    CONSTRAINT tasks_workflow_name_uniq UNIQUE (workflow_id, name),

    -- Both set or both null. Stops a half-written lease from looking valid.
    CONSTRAINT tasks_lease_consistent CHECK (
        (lease_owner IS NULL) = (lease_expires_at IS NULL)
    )
);

-- THE claim index. Partial, so it contains only tasks actually eligible to run
-- -- typically a tiny fraction of the table, and it shrinks as work completes.
-- tenant_id leads because the fair claim picks a tenant first, then claims
-- within it (R5).
CREATE INDEX tasks_claimable_idx ON tasks (tenant_id, scheduled_at, id)
    WHERE status IN ('READY','RETRY_WAIT');

-- The reaper's scan: which leases have expired. Partial for the same reason.
CREATE INDEX tasks_lease_expiry_idx ON tasks (lease_expires_at)
    WHERE status IN ('LEASED','RUNNING');

-- Workflow completion check and the task-tree endpoint.
CREATE INDEX tasks_workflow_status_idx ON tasks (workflow_id, status);

-- Per-tenant in-flight count, for the concurrency cap and the quota endpoint.
CREATE INDEX tasks_tenant_inflight_idx ON tasks (tenant_id)
    WHERE status IN ('LEASED','RUNNING');
