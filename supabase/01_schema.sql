-- שעון האתר: מערכת הסנכרון האוטומטית לאתרי התחדשות עירונית, עיריית אשדוד
-- כל הטבלאות בקידומת ac_. אין גישה ישירה לטבלאות: הכול דרך פונקציות עם מפתח עורך.

create extension if not exists pg_cron;

create table if not exists public.ac_editor_keys(
  key text primary key,
  label text,
  created_at timestamptz default now()
);

create table if not exists public.ac_settings(
  k text primary key,
  v text
);

create table if not exists public.ac_contacts(
  id bigserial primary key,
  role text not null,
  title text not null,
  sub text,
  email text,
  phone text,
  rova text,
  active boolean default true,
  sort int default 0
);

create table if not exists public.ac_sites(
  permit_no text primary key,
  address text not null,
  rova text,
  segment text,
  ptype text default 'M',
  developer text,
  developer_email text,
  contractor text,
  foreman_name text,
  foreman_phone text,
  foreman_email text,
  pr_phone text,
  plan_url text,
  walk_route text,
  infra_note text,
  near_edu text,
  edu_distance int,
  start_date date,
  end_date date,
  stage text default 'permit' check (stage in ('permit','form2','fenced','building','form4','closed')),
  fence_up_at date,
  ground_at date,
  fence_reminded boolean default false,
  fence_alerted boolean default false,
  form4_at timestamptz,
  score int,
  fix_token uuid default gen_random_uuid(),
  demo boolean default false,
  created_at timestamptz default now()
);

create table if not exists public.ac_events(
  id bigserial primary key,
  permit_no text,
  type text not null,
  title text,
  payload jsonb default '{}',
  created_at timestamptz default now()
);

create table if not exists public.ac_inspections(
  id bigserial primary key,
  permit_no text references public.ac_sites(permit_no) on delete cascade,
  inspector text,
  c jsonb not null,
  score int,
  note text,
  created_at timestamptz default now()
);

create table if not exists public.ac_findings(
  id bigserial primary key,
  permit_no text references public.ac_sites(permit_no) on delete cascade,
  source text default 'inspection',
  condition text not null,
  note text,
  due_at timestamptz,
  fixed_at timestamptz,
  fix_note text,
  escalated boolean default false,
  fine_amount numeric,
  fined_at timestamptz,
  paid_at timestamptz,
  created_at timestamptz default now()
);

create table if not exists public.ac_templates(
  id text primary key,
  n int,
  ev text,
  title text,
  roles text[],
  subj text,
  body text
);

create table if not exists public.ac_outbox(
  id bigserial primary key,
  permit_no text,
  template text,
  role text,
  role_title text,
  to_email text,
  subj text,
  body text,
  status text default 'pending' check (status in ('pending','sent','failed','no_address','held')),
  error text,
  created_at timestamptz default now(),
  sent_at timestamptz
);

create index if not exists ac_outbox_status on public.ac_outbox(status, created_at);
create index if not exists ac_events_site on public.ac_events(permit_no, created_at);
create index if not exists ac_findings_open on public.ac_findings(permit_no) where fixed_at is null;

alter table public.ac_editor_keys enable row level security;
alter table public.ac_settings enable row level security;
alter table public.ac_contacts enable row level security;
alter table public.ac_sites enable row level security;
alter table public.ac_events enable row level security;
alter table public.ac_inspections enable row level security;
alter table public.ac_findings enable row level security;
alter table public.ac_templates enable row level security;
alter table public.ac_outbox enable row level security;
-- בלי מדיניות: anon לא קורא ולא כותב ישירות. רק דרך הפונקציות שלמטה.

comment on table public.ac_sites is 'שעון האתר: כרטיס אתר התחדשות עירונית, מזהה אחד לפי מספר היתר';

insert into public.ac_settings(k,v) values
 ('notify','60'),('radius','150'),('seg','2'),('fence','90'),('fix','48'),('comp','24'),('gravel','7'),
 ('send_mode','off'),('test_to',''),('from_addr','שעון האתר <onboarding@resend.dev>'),
 ('base_url','https://shidrug-merchav-tsiburi.vercel.app'),
 ('last_route',''),('last_digest','')
on conflict (k) do nothing;

insert into public.ac_contacts(role,title,sub,sort) values
 ('bp','פיקוח על הבנייה','מקור המידע',1),
 ('city','פיקוח עירוני','המרחב הציבורי',2),
 ('rova','מנהלת הרובע','לכל רובע שורה משלו',3),
 ('moked','מוקד 106','מוקד עירוני',4),
 ('edu','מנהל החינוך','גנים ובתי ספר',5),
 ('infra','אגפי תשתית','דרכים, מאור, גינון, תנועה',6),
 ('arch','אדריכלית העיר','רצף הליכה וחזות',7),
 ('fin','גזבר וגבייה','קנסות ואגרות',8),
 ('ur','מנהלת התחדשות עירונית','בעלת המערכת',9),
 ('ceo','מנכ"ל','מקבל החלטות',10)
on conflict do nothing;
