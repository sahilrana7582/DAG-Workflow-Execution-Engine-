-- idempotency_records
--
-- A separate table rather than a column on workflows, so key lifetime is
-- decoupled from workflow lifetime. Keys expire (see expires_at); workflows do
-- not, and you should not have to delete a workflow to expire its key.
--
-- The unique constraint is the synchronization primitive. Do NOT check for
-- existence and then insert -- two concurrent submits both pass the check and
-- you get two workflows. Insert, catch 23505, then read the winner's row and
-- replay its response.

CREATE TABLE idempotency_records (
    id               uuid        PRIMARY KEY,
    tenant_id        uuid        NOT NULL REFERENCES tenants (id),

    -- The client's Idempotency-Key header, verbatim. Client-generated: only the
    -- caller knows whether a request is a retry of a previous intent or a new
    -- one, so the server can never derive this from request content.
    idempotency_key  text        NOT NULL CHECK (length(idempotency_key) BETWEEN 1 AND 255),

    -- sha256 of the canonicalized request body. Same key + different body is a
    -- client bug: reject it (422) rather than silently handing back the wrong
    -- workflow. This is what hashing is for here -- validating a key, not
    -- generating one.
    request_hash     bytea       NOT NULL CHECK (length(request_hash) = 32),

    -- IN_PROGRESS: the first request is still executing; a concurrent duplicate
    --   gets 409 and should retry.
    -- COMPLETED: response_status/response_body are populated; replay them
    --   verbatim so the caller cannot distinguish the retry from the original.
    status           text        NOT NULL DEFAULT 'IN_PROGRESS'
                                 CHECK (status IN ('IN_PROGRESS','COMPLETED')),

    workflow_id      uuid        REFERENCES workflows (id) ON DELETE CASCADE,
    response_status  int         CHECK (response_status BETWEEN 100 AND 599),
    response_body    jsonb,

    created_at       timestamptz NOT NULL DEFAULT now(),
    expires_at       timestamptz NOT NULL,

    -- Per tenant, never global: a shared key namespace would let one tenant
    -- probe for the existence of another's keys.
    CONSTRAINT idempotency_records_tenant_key_uniq UNIQUE (tenant_id, idempotency_key),

    -- A completed record must actually be able to answer a replay.
    CONSTRAINT idempotency_records_completed_has_response CHECK (
        status <> 'COMPLETED'
        OR (response_status IS NOT NULL AND response_body IS NOT NULL AND workflow_id IS NOT NULL)
    )
);

-- Drives the expiry reaper.
CREATE INDEX idempotency_records_expires_idx ON idempotency_records (expires_at);
