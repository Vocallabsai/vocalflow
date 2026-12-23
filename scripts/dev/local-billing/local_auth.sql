-- Stands in for Subspace's `auth` table: just what superduperfast reads (the sign-in phone, and
-- whether the account is blocked or deleted). Local only.
CREATE TABLE IF NOT EXISTS public.auth (
  id         uuid PRIMARY KEY,
  phone      text,
  fullname   text,
  is_blocked boolean NOT NULL DEFAULT false,
  is_deleted boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now()
);
