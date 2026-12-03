-- Stage 4 Item 10: security, audit and risk register privilege hardening.
-- Preserve all historical records and authenticated workflows.
DO $$
DECLARE
  t text;
BEGIN
  FOREACH t IN ARRAY ARRAY[
    'ft_bcdr_continuity_incidents',
    'ft_bcdr_incident_actions',
    'ft_business_disruption_incidents',
    'ft_document_access_audit',
    'ft_fraud_monitoring_rules',
    'ft_incident_reports',
    'ft_internal_audit_assignments',
    'ft_internal_audit_engagements',
    'ft_internal_audit_finding_evidence',
    'ft_internal_audit_findings',
    'ft_internal_audit_followups',
    'ft_internal_audit_plans',
    'ft_internal_audit_workpapers',
    'ft_risk_assessment_history',
    'ft_risk_compliance_events',
    'ft_risk_register',
    'ft_risk_treatment_action_items',
    'ft_security_access_review_items',
    'ft_security_access_reviews',
    'ft_security_control_exceptions',
    'ft_security_events',
    'ft_security_incidents',
    'ft_security_policy_acknowledgements',
    'ft_security_vulnerability_records',
    'ft_third_party_risk_assessments'
  ] LOOP
    EXECUTE format('REVOKE ALL PRIVILEGES ON TABLE public.%I FROM anon', t);
    EXECUTE format('REVOKE TRUNCATE ON TABLE public.%I FROM authenticated', t);
  END LOOP;
END $$;

REVOKE ALL PRIVILEGES ON TABLE public.ft_bi_risk_compliance_overview FROM anon;
REVOKE TRUNCATE ON TABLE public.ft_bi_risk_compliance_overview FROM authenticated;
ALTER VIEW public.ft_bi_risk_compliance_overview SET (security_invoker = true);
