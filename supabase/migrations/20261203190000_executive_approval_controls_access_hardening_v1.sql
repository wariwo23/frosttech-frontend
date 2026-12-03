-- Stage 4 Item 11: executive approval register access hardening.
-- Anonymous API access is not required. Authenticated access remains governed by
-- existing row-level policies: Super Administrator or explicit workflow permissions.
REVOKE ALL PRIVILEGES ON TABLE public.ft_workflow_approval_requests FROM PUBLIC, anon;
REVOKE ALL PRIVILEGES ON TABLE public.ft_workflow_approval_decisions FROM PUBLIC, anon;
REVOKE TRUNCATE ON TABLE public.ft_workflow_approval_requests FROM authenticated;
REVOKE TRUNCATE ON TABLE public.ft_workflow_approval_decisions FROM authenticated;

GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.ft_workflow_approval_requests TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.ft_workflow_approval_decisions TO authenticated;
