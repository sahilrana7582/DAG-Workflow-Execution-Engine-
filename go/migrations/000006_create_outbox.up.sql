-- outbox  (transactional outbox, R2)
--
-- Written in the SAME transaction as the state change it describes. A separate
-- publisher polls unpublished rows, publishes, and stamps published_at.
--
-- Delivery is at-least-once: the publisher can crash between the external
-- publish and the local commit, re-delivering on restart. That window is why
-- exactly-once is impossible here, and why R4 mandates deterministic
-- idempotency keys on every outbound call. Say at-least-once in the ADR; do not
-- claim exactly-once.

CREATE TABLE outbox (
    id            uuid        PRIMARY KEY,

    -- The workflow this message belongs to. A plain uuid, not an FK: outbox
    -- rows must stay publishable even while the aggregate is being deleted
    -- concurrently, and the publisher never joins on it.
    aggregate_id  uuid        NOT NULL,

    -- Links to events.id so a consumer can correlate and dedupe.
    event_id      uuid        NOT NULL,

    type          text        NOT NULL CHECK (length(type) BETWEEN 1 AND 128),
    payload       jsonb       NOT NULL DEFAULT '{}'::jsonb,

    -- Publish retry accounting. Past max attempts the row is dead-lettered (M3)
    -- rather than retried forever behind the rest of the backlog.
    attempts      int         NOT NULL DEFAULT 0 CHECK (attempts >= 0),
    last_error    text,

    created_at    timestamptz NOT NULL DEFAULT now(),
    published_at  timestamptz
);

-- The publisher's poll: oldest unpublished first, claimed with
-- FOR UPDATE SKIP LOCKED so several replicas publish concurrently without
-- duplicating. Partial, so it holds only the backlog -- and is empty when the
-- publisher is keeping up, which is the steady state you want.
CREATE INDEX outbox_unpublished_idx ON outbox (created_at, id)
    WHERE published_at IS NULL;
