BEGIN;
-- Lookup and stable keyset paging for projects with many buildings or buildings with many visits.
CREATE INDEX buildings_by_project ON public.buildings (company_id, project_id, id);
CREATE INDEX inspections_by_visit_time ON public.inspections (company_id, building_id, visited_at DESC, id DESC);
COMMIT;
