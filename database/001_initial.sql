BEGIN;
CREATE TABLE companies (
  id uuid PRIMARY KEY,
  name text NOT NULL CHECK (length(trim(name)) > 0)
);
CREATE TABLE members (
  company_id uuid REFERENCES companies,
  user_id uuid NOT NULL,
  role text NOT NULL CHECK (role IN ('admin','engineer')),
  PRIMARY KEY (company_id, user_id)
);
CREATE TABLE projects (
  company_id uuid REFERENCES companies,
  id uuid NOT NULL,
  name text NOT NULL,
  time_zone text NOT NULL,
  PRIMARY KEY (company_id, id)
);
CREATE TABLE buildings (
  company_id uuid NOT NULL,
  id uuid NOT NULL,
  project_id uuid NOT NULL,
  name text NOT NULL,
  PRIMARY KEY (company_id, id),
  FOREIGN KEY (company_id, project_id) REFERENCES projects
);
CREATE TABLE drawing_revisions (
  company_id uuid NOT NULL,
  building_id uuid NOT NULL,
  id uuid NOT NULL,
  file_key text NOT NULL,
  revision text NOT NULL,
  page_count integer NOT NULL CHECK (page_count > 0),
  PRIMARY KEY (company_id, building_id, id),
  FOREIGN KEY (company_id, building_id) REFERENCES buildings
);
CREATE TABLE inspections (
  company_id uuid NOT NULL,
  building_id uuid NOT NULL,
  id uuid NOT NULL,
  visited_at timestamptz NOT NULL,
  PRIMARY KEY (company_id, building_id, id),
  FOREIGN KEY (company_id, building_id) REFERENCES buildings
);
CREATE TABLE observations (
  company_id uuid NOT NULL,
  building_id uuid NOT NULL,
  inspection_id uuid NOT NULL,
  id uuid NOT NULL,
  drawing_revision_id uuid NOT NULL,
  author_id uuid NOT NULL,
  page integer NOT NULL CHECK (page >= 1),
  x double precision NOT NULL CHECK (x BETWEEN 0 AND 1),
  y double precision NOT NULL CHECK (y BETWEEN 0 AND 1),
  note text NOT NULL DEFAULT '',
  version bigint NOT NULL DEFAULT 1 CHECK (version > 0),
  updated_at timestamptz NOT NULL DEFAULT now(),
  deleted_at timestamptz,
  PRIMARY KEY (company_id, id),
  FOREIGN KEY (company_id, building_id, inspection_id) REFERENCES inspections,
  FOREIGN KEY (company_id, building_id, drawing_revision_id) REFERENCES drawing_revisions,
  FOREIGN KEY (company_id, author_id) REFERENCES members
);
CREATE INDEX observations_by_inspection ON observations(company_id, building_id, inspection_id);
CREATE TABLE photos (
  company_id uuid NOT NULL,
  id uuid NOT NULL,
  observation_id uuid NOT NULL,
  file_key text NOT NULL,
  PRIMARY KEY (company_id, id),
  FOREIGN KEY (company_id, observation_id) REFERENCES observations
);
COMMIT;
