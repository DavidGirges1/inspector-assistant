BEGIN;
-- Provisioned by the operator *after* verifying a member's identity. Do not infer from email.
CREATE TABLE public.workspace_identities (
  issuer text NOT NULL CHECK (length(issuer) BETWEEN 1 AND 1024),
  subject text NOT NULL CHECK (length(subject) BETWEEN 1 AND 512),
  user_id uuid UNIQUE NOT NULL,
  PRIMARY KEY (issuer, subject)
);
COMMIT;
