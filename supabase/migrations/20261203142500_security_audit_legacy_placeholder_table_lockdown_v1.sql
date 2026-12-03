-- Close the unused legacy placeholder table found during the Stage 4 Item 10 review.
-- It contains only id/created_at, has zero rows, has no RLS policies, and has no application-facing schema.
-- Keep the table in place for compatibility; remove direct API-role access only.
REVOKE ALL PRIVILEGES ON TABLE public."FrostTech" FROM PUBLIC, anon, authenticated;
