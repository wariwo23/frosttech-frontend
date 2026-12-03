-- Stage 4 Item 9: harden employee and HR access boundaries.
-- No employee, administrator, role, appointment, or HR records are modified.

REVOKE ALL PRIVILEGES ON TABLE public.admin_controls FROM anon, PUBLIC;

REVOKE ALL PRIVILEGES ON TABLE
  public.ft_hr_employee_profiles,
  public.ft_hr_attendance_records,
  public.ft_hr_employment_documents,
  public.ft_hr_exit_records,
  public.ft_hr_leave_records,
  public.ft_hr_onboarding_tasks,
  public.ft_hr_payroll_items,
  public.ft_hr_payroll_periods
FROM anon, PUBLIC;

-- TRUNCATE is not governed by row-level security. Remove it from authenticated
-- users so HR tables remain protected even if a broad table grant is present.
REVOKE TRUNCATE ON TABLE
  public.ft_hr_employee_profiles,
  public.ft_hr_attendance_records,
  public.ft_hr_employment_documents,
  public.ft_hr_exit_records,
  public.ft_hr_leave_records,
  public.ft_hr_onboarding_tasks,
  public.ft_hr_payroll_items,
  public.ft_hr_payroll_periods
FROM authenticated;

-- These SECURITY DEFINER routines already schema-qualify application objects.
-- An empty search_path removes public/temporary object-shadowing risk.
ALTER FUNCTION public.admin_create_frosttech_employee(text,text,text,text)
  SET search_path = '';
ALTER FUNCTION public.admin_list_frosttech_employees()
  SET search_path = '';

-- Appointment hold is intentionally unchanged and remains fail-closed.
