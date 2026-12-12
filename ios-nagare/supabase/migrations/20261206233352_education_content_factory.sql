-- Versioned educational analysis, virtual learning segments, reviewable activities,
-- budget controls, and a durable PGMQ work queue. This migration is additive.
-- Deliberately starts paused and does not enqueue the existing catalogue.

create extension if not exists pgmq;
create extension if not exists pgcrypto with schema extensions;
select pgmq.create('jojo_education');
select pgmq.create('jojo_education_dlq');

create table if not exists public.education_pipeline_settings (
  id boolean primary key default true check (id),
  paused boolean not null default true,
  pause_reason text,
  pilot_mode boolean not null default true,
  pilot_clip_limit integer not null default 30 check (pilot_clip_limit between 1 and 100),
  clips_started_in_pilot integer not null default 0 check (clips_started_in_pilot >= 0),
  interval_seconds integer not null default 360 check (interval_seconds between 60 and 86400),
  max_concurrency integer not null default 1 check (max_concurrency between 1 and 2),
  daily_clip_limit integer not null default 10 check (daily_clip_limit between 1 and 500),
  daily_spend_limit_usd numeric(10,4) not null default 3.00 check (daily_spend_limit_usd >= 0),
  per_job_reserve_usd numeric(10,4) not null default 0.10 check (per_job_reserve_usd between 0.01 and 2),
  auto_publish boolean not null default false,
  provider_mode text not null default 'hosted' check(provider_mode in ('hosted','local')),
  classifier_version text not null default 'jojo-ci-1',
  last_job_started_at timestamptz,
  last_worker_at timestamptz,
  updated_at timestamptz not null default now()
);
insert into public.education_pipeline_settings(id) values(true) on conflict(id) do nothing;

create table if not exists public.education_content_jobs (
  id uuid primary key default gen_random_uuid(),
  clip_id text not null references public.clips(id) on delete cascade,
  transcript_hash text not null check (transcript_hash ~ '^[a-f0-9]{64}$'),
  pipeline_version text not null,
  status text not null default 'pending' check(status in ('pending','analyzing','segmented','lesson_generated','validation_pending','approved','needs_review','published','rejected','unavailable','failed','dead_letter')),
  stage text not null default 'queued' check(stage in ('queued','classifying','segmenting','generating','validating','review','complete')),
  attempt_count integer not null default 0 check (attempt_count >= 0),
  max_attempts integer not null default 5 check(max_attempts between 1 and 10),
  next_attempt_at timestamptz not null default now(),
  checkpoint jsonb not null default '{}'::jsonb,
  error_code text,
  error_detail text,
  locked_at timestamptz,
  locked_by text,
  started_at timestamptz,
  finished_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(clip_id, transcript_hash, pipeline_version)
);
create index if not exists education_jobs_ready_idx on public.education_content_jobs(next_attempt_at, created_at) where status='pending';
create index if not exists education_jobs_status_idx on public.education_content_jobs(status, updated_at desc);

create table if not exists public.education_clip_assessments (
  id uuid primary key default gen_random_uuid(),
  job_id uuid not null unique references public.education_content_jobs(id) on delete cascade,
  clip_id text not null references public.clips(id) on delete cascade,
  transcript_hash text not null,
  pipeline_version text not null,
  assessment jsonb not null,
  model_provider text not null,
  model_name text not null,
  confidence numeric(4,3) check(confidence between 0 and 1),
  needs_human_review boolean not null default true,
  created_at timestamptz not null default now(),
  unique(clip_id, transcript_hash, pipeline_version)
);

create table if not exists public.education_segments (
  id uuid primary key default gen_random_uuid(),
  job_id uuid not null references public.education_content_jobs(id) on delete cascade,
  clip_id text not null references public.clips(id) on delete cascade,
  source_video_id text not null,
  source_start_ms bigint not null check(source_start_ms >= 0),
  source_end_ms bigint not null check(source_end_ms > source_start_ms),
  clip_start_ms bigint not null check(clip_start_ms >= 0),
  clip_end_ms bigint not null check(clip_end_ms > clip_start_ms),
  line_indexes integer[] not null check(cardinality(line_indexes) > 0),
  transcript_hash text not null,
  japanese_text text not null,
  english_translation text,
  target_vocabulary jsonb not null default '[]'::jsonb,
  target_grammar jsonb not null default '[]'::jsonb,
  jlpt_level text check(jlpt_level in ('N5','N4','N3','N2','N1')),
  learning_objective text,
  practice_types text[] not null default '{}',
  speech_register text,
  evidence jsonb not null default '{}'::jsonb,
  confidence numeric(4,3) check(confidence between 0 and 1),
  status text not null default 'needs_review' check(status in ('pending','analyzing','segmented','lesson_generated','validation_pending','approved','needs_review','published','rejected','unavailable')),
  rejection_reasons jsonb not null default '[]'::jsonb,
  reviewer_id text,
  reviewed_at timestamptz,
  published_at timestamptz,
  created_at timestamptz not null default now(),
  unique(job_id, clip_start_ms, clip_end_ms)
);
create index if not exists education_segments_review_idx on public.education_segments(status, created_at desc);
create index if not exists education_segments_catalog_idx on public.education_segments(jlpt_level, status, clip_id);

create table if not exists public.education_activities (
  id uuid primary key default gen_random_uuid(),
  segment_id uuid not null references public.education_segments(id) on delete cascade,
  kind text not null check(kind in ('speaking','listening','conversation','grammar','vocabulary')),
  payload jsonb not null,
  validation jsonb not null default '{}'::jsonb,
  status text not null default 'needs_review' check(status in ('pending','validation_pending','approved','needs_review','published','rejected','unavailable')),
  duplicate_of uuid references public.education_activities(id),
  rejection_reasons jsonb not null default '[]'::jsonb,
  reviewer_id text,
  reviewed_at timestamptz,
  published_at timestamptz,
  created_at timestamptz not null default now(),
  unique(segment_id, kind)
);
create index if not exists education_activities_review_idx on public.education_activities(status, created_at desc);

create table if not exists public.education_daily_ledger (
  day_utc date primary key,
  reserved_usd numeric(12,6) not null default 0 check(reserved_usd >= 0),
  actual_usd numeric(12,6) not null default 0 check(actual_usd >= 0),
  clips_started integer not null default 0 check(clips_started >= 0),
  updated_at timestamptz not null default now()
);
create table if not exists public.education_daily_jobs (
  day_utc date not null,
  job_id uuid not null references public.education_content_jobs(id) on delete cascade,
  primary key(day_utc,job_id)
);
create table if not exists public.education_ai_costs (
  id uuid primary key default gen_random_uuid(),
  reservation_id uuid not null unique,
  job_id uuid not null references public.education_content_jobs(id) on delete cascade,
  stage text not null,
  provider text not null,
  model text not null,
  input_tokens integer,
  output_tokens integer,
  estimated_cost_usd numeric(12,6) not null default 0,
  actual_cost_usd numeric(12,6),
  candidate_segments integer not null default 0,
  approved_activities integer not null default 0,
  created_at timestamptz not null default now(),
  settled_at timestamptz
);

alter table public.education_pipeline_settings enable row level security;
alter table public.education_content_jobs enable row level security;
alter table public.education_clip_assessments enable row level security;
alter table public.education_segments enable row level security;
alter table public.education_activities enable row level security;
alter table public.education_daily_ledger enable row level security;
alter table public.education_daily_jobs enable row level security;
alter table public.education_ai_costs enable row level security;
revoke all on public.education_pipeline_settings, public.education_content_jobs, public.education_clip_assessments,
  public.education_segments, public.education_activities, public.education_daily_ledger, public.education_daily_jobs, public.education_ai_costs
  from public, anon, authenticated;
grant all on public.education_pipeline_settings, public.education_content_jobs, public.education_clip_assessments,
  public.education_segments, public.education_activities, public.education_daily_ledger, public.education_daily_jobs, public.education_ai_costs
  to service_role;

create or replace function public.education_queue_send(p_queue text,p_message jsonb,p_delay integer default 0)
returns bigint language plpgsql security definer set search_path='' as $$
begin
  if coalesce((select auth.jwt()->>'role'),'') <> 'service_role' then raise exception 'forbidden'; end if;
  if p_queue not in ('jojo_education','jojo_education_dlq') then raise exception 'invalid queue'; end if;
  return pgmq.send(p_queue,p_message,greatest(p_delay,0));
end $$;
create or replace function public.education_queue_read(p_queue text,p_visibility integer default 900)
returns table(msg_id bigint,read_ct integer,vt timestamptz,enqueued_at timestamptz,message jsonb)
language plpgsql security definer set search_path='' as $$
begin
  if coalesce((select auth.jwt()->>'role'),'') <> 'service_role' then raise exception 'forbidden'; end if;
  if p_queue not in ('jojo_education','jojo_education_dlq') then raise exception 'invalid queue'; end if;
  return query select * from pgmq.read(p_queue,greatest(p_visibility,30),1);
end $$;
create or replace function public.education_queue_archive(p_queue text,p_msg_id bigint)
returns boolean language plpgsql security definer set search_path='' as $$
begin
  if coalesce((select auth.jwt()->>'role'),'') <> 'service_role' then raise exception 'forbidden'; end if;
  if p_queue not in ('jojo_education','jojo_education_dlq') then raise exception 'invalid queue'; end if;
  return pgmq.archive(p_queue,p_msg_id);
end $$;

create or replace function public.education_enqueue_clip(p_clip_id text)
returns uuid language plpgsql security definer set search_path='' as $$
declare c public.clips%rowtype; v_hash text; v_version text; v_job uuid; v_rows integer;
begin
  if coalesce((select auth.jwt()->>'role'),'') <> 'service_role' then raise exception 'forbidden'; end if;
  select * into c from public.clips where id=p_clip_id;
  if not found or not c.published then return null; end if;
  v_hash := encode(extensions.digest(convert_to(c.lines::text,'UTF8'),'sha256'),'hex');
  select classifier_version into v_version from public.education_pipeline_settings where id=true;
  insert into public.education_content_jobs(clip_id,transcript_hash,pipeline_version)
    values(c.id,v_hash,v_version) on conflict(clip_id,transcript_hash,pipeline_version) do nothing returning id into v_job;
  if v_job is not null then
    perform public.education_queue_send('jojo_education',jsonb_build_object('job_id',v_job));
  else
    select id into v_job from public.education_content_jobs where clip_id=c.id and transcript_hash=v_hash and pipeline_version=v_version;
  end if;
  return v_job;
end $$;

create or replace function public.education_current_transcript_hash(p_clip_id text)
returns text language plpgsql security definer set search_path='' as $$
declare v_hash text;
begin
  if coalesce((select auth.jwt()->>'role'),'') <> 'service_role' then raise exception 'forbidden'; end if;
  select encode(extensions.digest(convert_to(lines::text,'UTF8'),'sha256'),'hex') into v_hash from public.clips where id=p_clip_id;
  return v_hash;
end $$;

create or replace function public.education_reprocess_clip(p_clip_id text)
returns uuid language plpgsql security definer set search_path='' as $$
declare c public.clips%rowtype; v_hash text; v_version text; v_job uuid;
begin
  if coalesce((select auth.jwt()->>'role'),'') <> 'service_role' then raise exception 'forbidden'; end if;
  select * into c from public.clips where id=p_clip_id and published;
  if not found then return null; end if;
  v_hash:=encode(extensions.digest(convert_to(c.lines::text,'UTF8'),'sha256'),'hex');
  select classifier_version||'-manual-'||replace(gen_random_uuid()::text,'-','') into v_version from public.education_pipeline_settings where id=true;
  insert into public.education_content_jobs(clip_id,transcript_hash,pipeline_version) values(c.id,v_hash,v_version) returning id into v_job;
  perform public.education_queue_send('jojo_education',jsonb_build_object('job_id',v_job));
  return v_job;
end $$;

create or replace function public.education_enqueue_pilot(p_limit integer default 30)
returns integer language plpgsql security definer set search_path='' as $$
declare v_version text; v_limit integer; v_count integer:=0; v_job uuid; rec record;
begin
  if coalesce((select auth.jwt()->>'role'),'') <> 'service_role' then raise exception 'forbidden'; end if;
  select classifier_version,pilot_clip_limit into v_version,v_limit from public.education_pipeline_settings where id=true;
  v_limit := least(greatest(coalesce(p_limit,30),1),v_limit,30);
  for rec in
    with candidates as (
    select cl.id,encode(extensions.digest(convert_to(cl.lines::text,'UTF8'),'sha256'),'hex') transcript_hash,
      row_number() over(partition by cl.category,cl.difficulty order by cl.created_at,cl.id) diversity_rank
    from public.clips cl
    where cl.published and jsonb_typeof(cl.lines)='array' and jsonb_array_length(cl.lines)>0
      and not exists(select 1 from public.education_content_jobs j where j.clip_id=cl.id and j.pipeline_version=v_version
        and j.transcript_hash=encode(extensions.digest(convert_to(cl.lines::text,'UTF8'),'sha256'),'hex'))
    ) select * from candidates order by diversity_rank,transcript_hash limit v_limit
  loop
    insert into public.education_content_jobs(clip_id,transcript_hash,pipeline_version)
      values(rec.id,rec.transcript_hash,v_version) on conflict do nothing returning id into v_job;
    if v_job is not null then
      perform public.education_queue_send('jojo_education',jsonb_build_object('job_id',v_job));
      v_count:=v_count+1;
      v_job:=null;
    end if;
  end loop;
  update public.education_pipeline_settings set pilot_mode=true,pilot_clip_limit=v_limit,clips_started_in_pilot=0,
    paused=false,pause_reason=null,updated_at=now() where id=true;
  return v_count;
end $$;

create or replace function public.education_enqueue_next()
returns uuid language plpgsql security definer set search_path='' as $$
declare s public.education_pipeline_settings%rowtype; rec record; v_job uuid;
begin
  if coalesce((select auth.jwt()->>'role'),'') <> 'service_role' then raise exception 'forbidden'; end if;
  perform pg_advisory_xact_lock(hashtext('education_enqueue_next'));
  select * into s from public.education_pipeline_settings where id=true for update;
  if s.paused or s.pilot_mode or (s.last_job_started_at is not null and s.last_job_started_at+make_interval(secs=>s.interval_seconds)>now()) then return null; end if;
  if exists(select 1 from public.education_content_jobs where status in ('pending','analyzing')) then return null; end if;
  select cl.id,encode(extensions.digest(convert_to(cl.lines::text,'UTF8'),'sha256'),'hex') transcript_hash
    into rec from public.clips cl where cl.published and jsonb_typeof(cl.lines)='array' and jsonb_array_length(cl.lines)>0
      and not exists(select 1 from public.education_content_jobs j where j.clip_id=cl.id and j.transcript_hash=encode(extensions.digest(convert_to(cl.lines::text,'UTF8'),'sha256'),'hex') and j.pipeline_version=s.classifier_version)
    order by cl.created_at,cl.id limit 1;
  if not found then return null; end if;
  insert into public.education_content_jobs(clip_id,transcript_hash,pipeline_version) values(rec.id,rec.transcript_hash,s.classifier_version)
    on conflict(clip_id,transcript_hash,pipeline_version) do nothing returning id into v_job;
  if v_job is not null then perform public.education_queue_send('jojo_education',jsonb_build_object('job_id',v_job)); end if;
  return v_job;
end $$;

create or replace function public.education_reserve_spend(p_job_id uuid,p_stage text,p_amount numeric)
returns uuid language plpgsql security definer set search_path='' as $$
declare s public.education_pipeline_settings%rowtype; v_id uuid; v_day date := (now() at time zone 'utc')::date;
        is_new_job boolean;
begin
  if coalesce((select auth.jwt()->>'role'),'') <> 'service_role' then raise exception 'forbidden'; end if;
  perform pg_advisory_xact_lock(hashtext('education_daily_budget'));
  select * into s from public.education_pipeline_settings where id=true for update;
  if s.paused or p_amount<0 then return null; end if;
  insert into public.education_daily_ledger(day_utc) values(v_day) on conflict(day_utc) do nothing;
  if (select actual_usd+reserved_usd+p_amount from public.education_daily_ledger where day_utc=v_day)>s.daily_spend_limit_usd then
    update public.education_pipeline_settings set paused=true,pause_reason='daily_spend_limit',updated_at=now() where id=true;
    return null;
  end if;
  insert into public.education_daily_jobs(day_utc,job_id) values(v_day,p_job_id) on conflict do nothing;
  is_new_job:=found;
  if is_new_job and (select clips_started from public.education_daily_ledger where day_utc=v_day)>=s.daily_clip_limit then
    delete from public.education_daily_jobs where day_utc=v_day and job_id=p_job_id;
    update public.education_pipeline_settings set paused=true,pause_reason='daily_clip_limit',updated_at=now() where id=true;
    return null;
  end if;
  v_id:=gen_random_uuid();
  update public.education_daily_ledger set reserved_usd=reserved_usd+p_amount,clips_started=clips_started+case when is_new_job then 1 else 0 end,updated_at=now() where day_utc=v_day;
  insert into public.education_ai_costs(reservation_id,job_id,stage,provider,model,estimated_cost_usd)
    values(v_id,p_job_id,p_stage,'pending','pending',p_amount);
  return v_id;
end $$;

create or replace function public.education_settle_spend(p_reservation uuid,p_provider text,p_model text,p_input integer,p_output integer,p_actual numeric,p_candidates integer default 0,p_approved integer default 0)
returns boolean language plpgsql security definer set search_path='' as $$
declare c public.education_ai_costs%rowtype; v_day date; v_cap numeric;
begin
  if coalesce((select auth.jwt()->>'role'),'') <> 'service_role' then raise exception 'forbidden'; end if;
  select * into c from public.education_ai_costs where reservation_id=p_reservation for update;
  if not found then return false; end if;
  if c.settled_at is not null then return true; end if;
  v_day := (c.created_at at time zone 'utc')::date;
  update public.education_daily_ledger set reserved_usd=greatest(0,reserved_usd-c.estimated_cost_usd),
    actual_usd=actual_usd+greatest(0,coalesce(p_actual,c.estimated_cost_usd)),updated_at=now() where day_utc=v_day;
  update public.education_ai_costs set provider=left(coalesce(p_provider,'unknown'),80),model=left(coalesce(p_model,'unknown'),120),
    input_tokens=greatest(0,p_input),output_tokens=greatest(0,p_output),actual_cost_usd=case when p_actual is null then null else greatest(0,p_actual) end,
    candidate_segments=greatest(0,p_candidates),approved_activities=greatest(0,p_approved),settled_at=now() where id=c.id;
  select daily_spend_limit_usd into v_cap from public.education_pipeline_settings where id=true;
  if exists(select 1 from public.education_daily_ledger where day_utc=v_day and actual_usd+reserved_usd>=v_cap) then
    update public.education_pipeline_settings set paused=true,pause_reason='daily_spend_limit',updated_at=now() where id=true;
  end if;
  return true;
end $$;

create or replace function public.education_claim_due_job(p_job_id uuid,p_worker text)
returns setof public.education_content_jobs language plpgsql security definer set search_path='' as $$
declare s public.education_pipeline_settings%rowtype; v_running integer; v_was_started boolean;
begin
  if coalesce((select auth.jwt()->>'role'),'') <> 'service_role' then raise exception 'forbidden'; end if;
  perform pg_advisory_xact_lock(hashtext('education_job_claim'));
  select * into s from public.education_pipeline_settings where id=true for update;
  update public.education_pipeline_settings set last_worker_at=now() where id=true;
  if s.paused then return; end if;
  if s.pilot_mode and s.clips_started_in_pilot>=s.pilot_clip_limit then
    update public.education_pipeline_settings set paused=true,pause_reason='pilot_clip_limit',updated_at=now() where id=true;
    return;
  end if;
  if (s.last_job_started_at is not null and s.last_job_started_at+make_interval(secs=>s.interval_seconds)>now()) then return; end if;
  with stale as (
    update public.education_content_jobs set status=case when attempt_count>=max_attempts then 'dead_letter' else 'pending' end,
      stage='queued',next_attempt_at=now(),error_code='worker_timeout',error_detail='Worker lock expired; job recovered for retry',locked_at=null,locked_by=null,
      finished_at=case when attempt_count>=max_attempts then now() else null end,updated_at=now()
      where status='analyzing' and locked_at<now()-interval '20 minutes' returning id
  ), charged as (
    update public.education_ai_costs c set actual_cost_usd=null,settled_at=now(),provider='unknown',model='unknown'
      from stale where c.job_id=stale.id and c.settled_at is null returning c.created_at,c.estimated_cost_usd
  )
  update public.education_daily_ledger l set reserved_usd=greatest(0,l.reserved_usd-charged.estimated_cost_usd),
    actual_usd=l.actual_usd+charged.estimated_cost_usd,updated_at=now()
    from charged where l.day_utc=(charged.created_at at time zone 'utc')::date;
  perform public.education_queue_send(case when j.status='dead_letter' then 'jojo_education_dlq' else 'jojo_education' end,
    jsonb_build_object('job_id',j.id,'code','worker_timeout'),case when j.status='dead_letter' then 0 else 0 end)
    from public.education_content_jobs j where j.error_code='worker_timeout' and j.updated_at>now()-interval '1 second';
  select count(*) into v_running from public.education_content_jobs where status='analyzing' and locked_at>now()-interval '20 minutes';
  if v_running>=s.max_concurrency then return; end if;
  select started_at is not null into v_was_started from public.education_content_jobs where id=p_job_id and status='pending' for update;
  return query update public.education_content_jobs j set status='analyzing',stage='classifying',attempt_count=attempt_count+1,
    locked_at=now(),locked_by=left(p_worker,80),started_at=coalesce(started_at,now()),updated_at=now()
    where j.id=p_job_id and j.status='pending' and j.next_attempt_at<=now() returning j.*;
  if found then
    update public.education_pipeline_settings set last_job_started_at=now(),clips_started_in_pilot=clips_started_in_pilot+case when pilot_mode and not coalesce(v_was_started,false) then 1 else 0 end where id=true;
  end if;
end $$;

create or replace function public.education_stats()
returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb;
begin
  if coalesce((select auth.jwt()->>'role'),'') <> 'service_role' then raise exception 'forbidden'; end if;
  select jsonb_build_object(
    'settings',(select to_jsonb(s)-'id' from public.education_pipeline_settings s where id=true),
    'clips_total',(select count(*) from public.clips),
    'jobs_by_status',(select coalesce(jsonb_object_agg(status,n), '{}'::jsonb) from (select status,count(*) n from public.education_content_jobs group by status) q),
    'segments_by_status',(select coalesce(jsonb_object_agg(status,n), '{}'::jsonb) from (select status,count(*) n from public.education_segments group by status) q),
    'activities_by_kind',(select coalesce(jsonb_object_agg(kind,n), '{}'::jsonb) from (select kind,count(*) n from public.education_activities group by kind) q),
    'activities_by_status',(select coalesce(jsonb_object_agg(status,n), '{}'::jsonb) from (select status,count(*) n from public.education_activities group by status) q),
    'assessed_clips',(select count(*) from public.education_clip_assessments),
    'average_processing_seconds',(select coalesce(round(avg(extract(epoch from finished_at-started_at))::numeric,1),0) from public.education_content_jobs where finished_at is not null and started_at is not null),
    'daily_published',(select count(*) from public.education_activities where status='published' and published_at >= (now() at time zone 'utc')::date),
    'jlpt_coverage',(select coalesce(jsonb_object_agg(level,n), '{}'::jsonb) from (select assessment->'jlpt'->>'level' level,count(*) n from public.education_clip_assessments where assessment->'jlpt'->>'level' in ('N5','N4','N3','N2','N1') group by 1) q),
    'topic_coverage',(select coalesce(jsonb_object_agg(topic,n), '{}'::jsonb) from (select left(coalesce(assessment->>'topic','unknown'),80) topic,count(*) n from public.education_clip_assessments group by 1 order by count(*) desc limit 20) q),
    'genre_coverage',(select coalesce(jsonb_object_agg(genre,n), '{}'::jsonb) from (select left(coalesce(assessment->>'genre','unknown'),80) genre,count(*) n from public.education_clip_assessments group by 1 order by count(*) desc limit 20) q),
    'pending_review',(select count(*) from public.education_activities where status in ('needs_review','validation_pending')),
    'segments_pending_review',(select count(*) from public.education_segments where status in ('needs_review','validation_pending')),
    'today_costs',(select jsonb_build_object('reserved',reserved_usd,'actual',actual_usd,'clips_started',clips_started) from public.education_daily_ledger where day_utc=(now() at time zone 'utc')::date),
    'reported_today_cost_usd',(select coalesce(sum(actual_cost_usd),0) from public.education_ai_costs where created_at >= (now() at time zone 'utc')::date and actual_cost_usd is not null),
    'total_cost_usd',(select coalesce(sum(coalesce(actual_cost_usd,estimated_cost_usd)),0) from public.education_ai_costs),
    'reported_total_cost_usd',(select coalesce(sum(actual_cost_usd),0) from public.education_ai_costs where actual_cost_usd is not null),
    'last_worker_at',(select last_worker_at from public.education_pipeline_settings where id=true),
    'next_run_at',(select case when paused then null else greatest(coalesce(last_job_started_at,now())+make_interval(secs=>interval_seconds),now()) end from public.education_pipeline_settings where id=true),
    'recent_jobs',(select coalesce(jsonb_agg(to_jsonb(q) order by updated_at desc),'[]'::jsonb) from (select id,clip_id,status,stage,attempt_count,error_code,error_detail,created_at,updated_at from public.education_content_jobs order by updated_at desc limit 30) q),
    'review_items',(select coalesce(jsonb_agg(to_jsonb(q) order by created_at),'[]'::jsonb) from (select a.id,a.kind,a.status,a.payload,s.id segment_id,s.clip_id,s.source_video_id,s.source_start_ms,s.source_end_ms,s.japanese_text,s.english_translation,s.jlpt_level,s.learning_objective,a.created_at from public.education_activities a join public.education_segments s on s.id=a.segment_id where a.status in ('needs_review','validation_pending','approved') order by a.created_at limit 50) q)
  ) into result;
  return result;
end $$;

create or replace function public.education_review_activity(p_activity uuid,p_action text,p_reviewer text,p_reason text default null)
returns boolean language plpgsql security definer set search_path='' as $$
declare v_segment uuid;
begin
  if coalesce((select auth.jwt()->>'role'),'') <> 'service_role' then raise exception 'forbidden'; end if;
  if p_action not in ('approve','reject','needs_review') then raise exception 'invalid action'; end if;
  update public.education_activities set status=case p_action when 'approve' then 'approved' when 'reject' then 'rejected' else 'needs_review' end,
    reviewer_id=left(p_reviewer,120),reviewed_at=now(),rejection_reasons=case when p_action='reject' then jsonb_build_array(left(coalesce(p_reason,'Rejected by reviewer'),500)) else '[]'::jsonb end
    where id=p_activity and status in ('needs_review','validation_pending','approved');
  if not found then return false; end if;
  select segment_id into v_segment from public.education_activities where id=p_activity;
  update public.education_segments set status=case when p_action='approve' then 'approved'
      when p_action='reject' and not exists(select 1 from public.education_activities other where other.segment_id=v_segment and other.status not in ('rejected','unavailable')) then 'rejected'
      when p_action='needs_review' then 'needs_review' else status end,
    reviewer_id=left(p_reviewer,120),reviewed_at=now(),rejection_reasons=case when p_action='reject' then jsonb_build_array(left(coalesce(p_reason,'Rejected by reviewer'),500)) else '[]'::jsonb end
    where id=v_segment;
  return true;
end $$;

create or replace function public.education_publish_activity(p_activity uuid)
returns boolean language plpgsql security definer set search_path='' as $$
declare v_segment uuid;
begin
  if coalesce((select auth.jwt()->>'role'),'') <> 'service_role' then raise exception 'forbidden'; end if;
  select segment_id into v_segment from public.education_activities where id=p_activity and status='approved' for update;
  if not found then return false; end if;
  if not exists(select 1 from public.education_segments s join public.clips c on c.id=s.clip_id where s.id=v_segment and s.status in ('approved','published') and c.published) then return false; end if;
  update public.education_activities set status='published',published_at=now() where id=p_activity and status='approved';
  update public.education_segments set status='published',published_at=now() where id=v_segment and status='approved';
  return true;
end $$;

revoke all on function public.education_queue_send(text,jsonb,integer),public.education_queue_read(text,integer),public.education_queue_archive(text,bigint),
  public.education_enqueue_clip(text),public.education_current_transcript_hash(text),public.education_reprocess_clip(text),public.education_enqueue_pilot(integer),public.education_enqueue_next(),public.education_reserve_spend(uuid,text,numeric),
  public.education_settle_spend(uuid,text,text,integer,integer,numeric,integer,integer),public.education_claim_due_job(uuid,text),
  public.education_stats(),public.education_review_activity(uuid,text,text,text),public.education_publish_activity(uuid) from public,anon,authenticated;
grant execute on function public.education_queue_send(text,jsonb,integer),public.education_queue_read(text,integer),public.education_queue_archive(text,bigint),
  public.education_enqueue_clip(text),public.education_current_transcript_hash(text),public.education_reprocess_clip(text),public.education_enqueue_pilot(integer),public.education_enqueue_next(),public.education_reserve_spend(uuid,text,numeric),
  public.education_settle_spend(uuid,text,text,integer,integer,numeric,integer,integer),public.education_claim_due_job(uuid,text),
  public.education_stats(),public.education_review_activity(uuid,text,text,text),public.education_publish_activity(uuid) to service_role;

create or replace function public.education_enqueue_new_clip()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  if tg_op='UPDATE' and new.lines is not distinct from old.lines then return new; end if;
  perform public.education_enqueue_clip(new.id);
  return new;
end $$;
drop trigger if exists education_enqueue_new_clip on public.clips;
create trigger education_enqueue_new_clip after insert or update of lines,published on public.clips
  for each row execute function public.education_enqueue_new_clip();

create or replace view public.published_education_activities as
  select a.id,a.kind,a.payload,s.id as segment_id,s.clip_id,s.source_video_id,s.source_start_ms,s.source_end_ms,
    s.clip_start_ms,s.clip_end_ms,s.line_indexes,s.japanese_text,s.english_translation,s.jlpt_level,s.learning_objective,a.published_at,
    s.practice_types,s.speech_register,s.target_vocabulary,s.target_grammar
  from public.education_activities a join public.education_segments s on s.id=a.segment_id
  join public.clips c on c.id=s.clip_id
  where a.status='published' and s.status='published' and c.published;
revoke all on public.published_education_activities from public,anon,authenticated;
grant select on public.published_education_activities to anon,authenticated;

-- Cron only polls the bounded worker. The setting is paused by default; no paid work can start
-- until an operator explicitly enables a pilot through the authenticated admin endpoint.
create extension if not exists pg_cron with schema pg_catalog;
create extension if not exists pg_net with schema extensions;
select cron.schedule('jojo-education-worker','* * * * *', $$
  select net.http_post(
    url := (select decrypted_secret from vault.decrypted_secrets where name='project_url') || '/functions/v1/education-worker',
    headers := jsonb_build_object('Content-Type','application/json','Authorization','Bearer '||(select decrypted_secret from vault.decrypted_secrets where name='catalog_bearer'),
      'x-admin-token',(select decrypted_secret from vault.decrypted_secrets where name='admin_token')),
    body := '{"source":"cron"}'::jsonb, timeout_milliseconds := 150000
  ) where exists(select 1 from public.education_pipeline_settings where id=true and not paused);
$$);
