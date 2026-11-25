-- Итерация 6. Дополнение схемы итерации 5 для архитектурных решений:
--   login_token     — одноразовые magic link (ADR-005, UC-03);
--   background_job  — транзакционная очередь задач / outbox (ADR-004): AI-сводки, уведомления,
--                     сверка платежей. Применять после 01_schema.sql.
BEGIN;
SET search_path TO progressly, public;

CREATE TABLE login_token (
  token_hash  text PRIMARY KEY CHECK (token_hash ~ '^[0-9a-f]{64}$'),
  email       text NOT NULL CHECK (email = lower(btrim(email)) AND email <> ''),
  created_at  timestamptz NOT NULL DEFAULT now(),
  expires_at  timestamptz NOT NULL,
  used_at     timestamptz,
  CHECK (expires_at > created_at AND expires_at <= created_at + interval '15 minutes'),
  CHECK (used_at >= created_at)
);
CREATE INDEX login_token_email_idx ON login_token(email, created_at);

CREATE TABLE background_job (
  id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  kind          text NOT NULL CHECK (kind IN ('GENERATE_SUMMARY','NOTIFY','SEND_MAGIC_LINK',
                                              'RECONCILE_PAYMENT','RENEW_SUBSCRIPTION')),
  dedup_key     text NOT NULL,             -- ключ идемпотентности задачи
  user_id       uuid REFERENCES app_user ON DELETE CASCADE,
  payload       jsonb NOT NULL DEFAULT '{}' CHECK (jsonb_typeof(payload) = 'object'),
  status        text NOT NULL DEFAULT 'QUEUED' CHECK (status IN ('QUEUED','RUNNING','DONE','FAILED')),
  attempts      integer NOT NULL DEFAULT 0 CHECK (attempts BETWEEN 0 AND 10),
  max_attempts  integer NOT NULL DEFAULT 3 CHECK (max_attempts BETWEEN 1 AND 10),
  run_after     timestamptz NOT NULL DEFAULT now(),
  locked_until  timestamptz,
  result_id     uuid,                      -- например, ai_summary.id
  error_code    text,
  created_at    timestamptz NOT NULL DEFAULT now(),
  finished_at   timestamptz,
  CHECK (attempts <= max_attempts),
  CHECK ((status IN ('DONE','FAILED')) = (finished_at IS NOT NULL))
);
-- Одна активная задача на ключ: повторный POST /summaries за тот же период вернёт ту же задачу.
CREATE UNIQUE INDEX background_job_active_uq ON background_job(kind, dedup_key)
  WHERE status IN ('QUEUED','RUNNING');
CREATE INDEX background_job_ready_idx ON background_job(run_after) WHERE status = 'QUEUED';

COMMIT;

-- Выборка задачи обработчиком (несколько экземпляров worker не берут одну и ту же):
-- UPDATE background_job SET status = 'RUNNING', attempts = attempts + 1,
--        locked_until = now() + interval '2 minutes'
--  WHERE id = (SELECT id FROM background_job
--               WHERE status = 'QUEUED' AND run_after <= now()
--               ORDER BY run_after FOR UPDATE SKIP LOCKED LIMIT 1)
-- RETURNING *;
