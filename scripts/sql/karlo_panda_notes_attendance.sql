-- 2026-12-28: who came to the meeting and when, on the user's request ("notes wala table h usme
-- attendance wala map krdena h"). Run on the Subspace Hasura (db.subspace.money, source `default`)
-- with run_sql, then apply karlo_panda_notes_attendance.hasura.json. Idempotent; only adds a nullable
-- column, so older apps and rows are unaffected. NULL: not a Google Meet call, or an older app.
-- Shape (written by PandaNotesSync.attendanceJSON in the Mac app; times are UTC):
--   {"version": 1, "count": 2, "people": [
--     {"name": "Riya", "me": false, "joined_at": "…Z", "ended_at": "…Z", "status": "left", "minutes": 34,
--      "stays": [{"from": "…Z", "to": "…Z", "status": "left"}]}]}
-- status: "stayed" (to the end), "left", or "last_seen" (out of view at `ended_at`; may have stayed).
SET LOCAL lock_timeout = '5s';
ALTER TABLE public.karlo_panda_notes ADD COLUMN IF NOT EXISTS attendance jsonb
  CONSTRAINT karlo_panda_notes_attendance_check
  CHECK (attendance IS NULL OR (jsonb_typeof(attendance) = 'object' AND octet_length(attendance::text) <= 1000000));
