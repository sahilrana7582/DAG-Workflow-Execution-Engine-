-- workflows
--
-- Ids are UUIDv7, generated in the application (Postgres 16 has no uuidv7()).
-- Time-ordered keys keep the B-tree from fragmenting under write load and give
-- cursor pagination a natural sort key. Use github.com/google/uuid's NewV7.
--
-- Status is text + CHECK rather than a Postgres ENUM. Enums are more type-safe,
-- but ALTER TYPE is awkward inside transactional migrations and values cannot
-- be removed. R10 requires an expand/contract migration with two code versions
-- live simultaneously; text + CHECK makes that a normal two-step (widen the
-- constraint, deploy, narrow it) instead of a fight. Same choice throughout.

CREATE TABLE workflows (
    id           uuid        PRIMARY KEY,
    tenant_id    uuid        NOT NULL REFERENCES tenants (id),

    -- (name, version) identifies which definition this is an instance of.
    -- Deliberately NOT unique: a tenant runs the same workflow many times.
    name         text        NOT NULL CHECK (length(name) BETWEEN 1 AND 255),
    version      int         NOT NULL DEFAULT 1 CHECK (version > 0),

    status       text        NOT NULL DEFAULT 'PENDING'
                             CHECK (status IN ('PENDING','RUNNING','COMPLETED','FAILED','CANCELLED')),

    input        jsonb       NOT NULL DEFAULT '{}'::jsonb,
    output       jsonb,
    error        jsonb,

    created_at   timestamptz NOT NULL DEFAULT now(),
    started_at   timestamptz,
    finished_at  timestamptz,

    -- A workflow that has finished must say when. Cheap invariant that catches
    -- a whole class of state-machine bugs at the database boundary.
    CONSTRAINT workflows_terminal_has_finished_at CHECK (
        (status IN ('COMPLETED','FAILED','CANCELLED')) = (finished_at IS NOT NULL)
    )
);

-- Tenant-scoped listing, newest first. tenant_id leads every index on this
-- table: isolation is a data-access concern (R12), so the access path should
-- make a tenant-blind query awkward to write.
CREATE INDEX workflows_tenant_created_idx ON workflows (tenant_id, created_at DESC, id DESC);

-- "Which of this tenant's workflows are still live" -- concurrency cap and the
-- quota endpoint. Partial, so it holds only in-flight work.
CREATE INDEX workflows_tenant_status_idx ON workflows (tenant_id, status)
    WHERE status IN ('PENDING','RUNNING');
