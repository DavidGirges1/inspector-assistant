BEGIN;
-- A completed visit must keep its author's identity without preventing removal of access.
-- Freeze changes to pins across the backfill/FK swap. Run once in a private maintenance window.
LOCK TABLE public.observations IN SHARE ROW EXCLUSIVE MODE;
CREATE TABLE public.inspection_authors (
  company_id uuid NOT NULL REFERENCES public.companies,
  user_id uuid NOT NULL,
  PRIMARY KEY (company_id, user_id)
);
INSERT INTO public.inspection_authors SELECT DISTINCT company_id, author_id FROM public.observations;
ALTER TABLE public.observations ADD CONSTRAINT observations_recorded_author_fk
  FOREIGN KEY(company_id,author_id) REFERENCES public.inspection_authors(company_id,user_id);
ALTER TABLE public.observations DROP CONSTRAINT observations_company_id_author_id_fkey;
-- No direct author-registry privileges for the API. Pin creation still requires an active
-- member, including direct SQL inserts. A removed member's immutable attribution remains.
CREATE FUNCTION public.record_active_inspection_author() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
BEGIN
  PERFORM 1 FROM public.members WHERE company_id=NEW.company_id AND user_id=NEW.author_id FOR KEY SHARE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'An active inspection author is required' USING ERRCODE='23503', CONSTRAINT='inspection_author_active';
  END IF;
  INSERT INTO public.inspection_authors(company_id,user_id) VALUES (NEW.company_id,NEW.author_id)
    ON CONFLICT DO NOTHING;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.record_active_inspection_author() FROM PUBLIC;
CREATE TRIGGER require_active_inspection_author BEFORE INSERT OR UPDATE OF company_id, author_id
  ON public.observations FOR EACH ROW EXECUTE FUNCTION public.record_active_inspection_author();
CREATE INDEX observations_by_visit_id ON public.observations(company_id,building_id,inspection_id,id) WHERE deleted_at IS NULL;
COMMIT;
