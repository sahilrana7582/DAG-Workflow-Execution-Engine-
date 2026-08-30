-- events  (append-only audit log)
--
-- `sequence` is a global BIGSERIAL rather than a per-workflow counter. A
-- per-workflow counter means UPDATE workflows SET next_seq = next_seq + 1 on
-- every transition, which takes a row lock and serializes every concurrent task
-- completion within the workflow -- brutal for a wide fanout. A global sequence
-- is monotonic within a workflow too (all a cursor needs) and costs no lock.
-- Gaps are fine; cursors do not require density.
--
-- Known caveat, worth an ADR: sequence values are assigned at INSERT but
-- transactions commit out of order, so a reader tailing by sequence can skip an
-- event assigned a lower number that committed later. The outbox publisher
-- sidesteps this entirely by polling `published_at IS NULL` rather than by
-- cursor. If you later drive SSE off a sequence cursor, you need xmin/snapshot
-- tracking to close that window.

CREATE TABLE events (
    sequence     bigserial   PRIMARY KEY,

    -- Stable identity for downstream deduplication. Publishing is at-least-once
    -- (R2, R4); consumers dedupe on this, not on `sequence`.
    id           uuid        NOT NULL UNIQUE,

    workflow_id  uuid        NOT NULL REFERENCES workflows (id) ON DELETE CASCADE,
    task_id      uuid        REFERENCES tasks (id) ON DELETE CASCADE,

    type         text        NOT NULL CHECK (length(type) BETWEEN 1 AND 128),
    payload      jsonb       NOT NULL DEFAULT '{}'::jsonb,
    occurred_at  timestamptz NOT NULL DEFAULT now()
);

-- Cursor pagination for GET /v1/workflows/{id}/events. No OFFSET.
CREATE INDEX events_workflow_sequence_idx ON events (workflow_id, sequence);
