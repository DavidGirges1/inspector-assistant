-- Run against a disposable development database with 001_initial.sql installed.
BEGIN;
DO $$
DECLARE
  company uuid := gen_random_uuid();
  outsider uuid := gen_random_uuid();
  engineer uuid := gen_random_uuid();
  project uuid := gen_random_uuid();
  building uuid := gen_random_uuid();
  drawing uuid := gen_random_uuid();
  visit uuid := gen_random_uuid();
  pin uuid := gen_random_uuid();
BEGIN
  INSERT INTO companies VALUES (company, 'Demo'), (outsider, 'Other team');
  INSERT INTO members VALUES (company, engineer, 'engineer');
  INSERT INTO projects VALUES (company, project, 'Site', 'Africa/Cairo');
  INSERT INTO buildings VALUES (company, building, project, 'A');
  INSERT INTO drawing_revisions VALUES (company, building, drawing, 'test/file', 'A', 1);
  INSERT INTO inspections VALUES (company, building, visit, now());
  INSERT INTO observations VALUES (company, building, visit, pin, drawing, engineer, 1, 0, 1, 'Check this location');
  INSERT INTO photos VALUES (company, gen_random_uuid(), pin, 'test/1'),
                            (company, gen_random_uuid(), pin, 'test/2');
  BEGIN
    INSERT INTO photos VALUES (outsider, gen_random_uuid(), pin, 'test/wrong');
    RAISE EXCEPTION 'Cross-company reference was accepted';
  EXCEPTION WHEN foreign_key_violation THEN NULL;
  END;
  BEGIN
    UPDATE observations SET x = 1.01 WHERE id = pin;
    RAISE EXCEPTION 'Out-of-bounds pin was accepted';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
END $$;
ROLLBACK;
