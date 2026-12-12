-- Zibi meeting notes, for Oplo's MCP to read a day's notes (Sources/VocalFlow/ZibiNotesSync.swift).
-- One row per Zibi meeting note: its title, meeting time and AI notes (Markdown + plain text),
-- never the transcript, typed notes or audio. The Zibi apps write rows with the user's own login
-- token; deleting a note in Zibi sets deleted_at. Touches no other table (no foreign key to auth).
-- Run on the Subspace Hasura (db.subspace.money), then the Hasura steps at the end.
-- Idempotent: safe to run twice.

CREATE TABLE IF NOT EXISTS public.karlo_zibi_notes (
  id                 uuid PRIMARY KEY DEFAULT gen_random_uuid(),  -- the note's id in Zibi
  user_id            uuid NOT NULL,                               -- set by Hasura from the token
  title              text NOT NULL DEFAULT '' CHECK (char_length(title) <= 1000),
  body_md            text NOT NULL DEFAULT '' CHECK (char_length(body_md) <= 200000),
  body_text          text NOT NULL DEFAULT '' CHECK (char_length(body_text) <= 200000),
  meeting_started_at timestamptz NOT NULL,
  meeting_ended_at   timestamptz,
  duration_seconds   integer CHECK (duration_seconds >= 0),
  source             text NOT NULL DEFAULT 'zibi',
  created_at         timestamptz NOT NULL DEFAULT now(),
  updated_at         timestamptz NOT NULL DEFAULT now(),
  deleted_at         timestamptz
);
-- A person's notes by meeting time: what the MCP asks for.
CREATE INDEX IF NOT EXISTS karlo_zibi_notes_user_started_idx
  ON public.karlo_zibi_notes (user_id, meeting_started_at DESC) WHERE deleted_at IS NULL;

-- Hasura, after the SQL (karlo_zibi_notes.hasura.json is the same as one metadata API call):
--   1. Track public.karlo_zibi_notes.
--   2. Role `user` (the login token's role), every rule scoped to user_id = X-Hasura-User-Id:
--      insert  check own rows; column preset user_id = X-Hasura-User-Id; columns id, title,
--              body_md, body_text, meeting_started_at, meeting_ended_at, duration_seconds,
--              updated_at, deleted_at
--      select  own rows, all columns (the app's upsert returns id)
--      update  own rows (filter and check); the insert columns except id
--      no delete permission: notes are soft-deleted
--   Nothing on any other table, role or relationship.
