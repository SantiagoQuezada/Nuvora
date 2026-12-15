create role anon;
create role authenticated;
create role service_role bypassrls;
create role authenticator noinherit;
grant anon, authenticated, service_role to authenticator;

-- Hosted projects with the legacy Data API defaults grant these privileges
-- on objects created by postgres in public, in addition to PostgreSQL defaults.
alter default privileges for role postgres in schema public
  grant all on tables to anon, authenticated, service_role;
alter default privileges for role postgres in schema public
  grant all on sequences to anon, authenticated, service_role;
alter default privileges for role postgres in schema public
  grant execute on functions to anon, authenticated, service_role;
create schema auth;
create schema storage;
create schema extensions;
create extension pgcrypto with schema extensions;
create table auth.users(
  id uuid primary key,email text,encrypted_password text,email_confirmed_at timestamptz,
  last_sign_in_at timestamptz,raw_user_meta_data jsonb,raw_app_meta_data jsonb,
  banned_until timestamptz,deleted_at timestamptz
);
create function auth.uid() returns uuid language sql stable
  as $$select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid$$;
grant usage on schema auth to anon,authenticated;
create table storage.buckets(
  id text primary key,name text,public boolean,file_size_limit bigint,allowed_mime_types text[]
);
create table storage.objects(id uuid primary key default gen_random_uuid(),bucket_id text references storage.buckets,name text,metadata jsonb,version text);
alter table storage.objects enable row level security;
grant usage on schema storage to authenticated;
grant select on storage.objects to authenticated;
grant usage on schema storage to service_role;
grant select,insert,update,delete on storage.objects to service_role;

create function auth.jwt() returns jsonb language sql stable
  as $$select coalesce(nullif(current_setting('request.jwt.claims',true),'')::jsonb,'{}'::jsonb)$$;
