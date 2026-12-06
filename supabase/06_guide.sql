-- הנחיות תכנוניות ועיצוביות לאתר: מסמך חי, צ'קליסט לפי אתר, שליחה במייל, ועריכת מסמכים מתוך האפליקציה
-- קריאת המסמך פתוחה לכולם (זה מסמך הנחיות ליזמים ולקבלנים). עריכה רק עם מפתח עורך.
-- סימון צ'קליסט: עם מפתח עורך, או עם קישור מנהל העבודה של האתר (fix_token).

alter table public.ac_contacts add column if not exists person text;
alter table public.ac_contacts add column if not exists src text;
alter table public.ac_contacts add column if not exists verified boolean default false;

create table if not exists public.ac_guide_chapters(
  k text primary key,
  sort int default 0,
  title text not null,
  insight text,
  updated_at timestamptz default now()
);

create table if not exists public.ac_guide_items(
  id bigserial primary key,
  ch text references public.ac_guide_chapters(k) on delete cascade,
  sort int default 0,
  txt text not null,
  src text default 'L',          -- L מסמך ליאור · E נספח המפרטים · A אדריכלית העיר (אפשר כמה, למשל 'LA')
  gate text default 'run' check (gate in ('f2','lic','run','f4')),
  who text default 'dev' check (who in ('dev','city')),
  sizes text default 'SML',
  updated_at timestamptz default now()
);

create table if not exists public.ac_guide_checks(
  label text not null,
  item_id bigint references public.ac_guide_items(id) on delete cascade,
  ok boolean default false,
  note text,
  by_whom text,
  updated_at timestamptz default now(),
  primary key(label,item_id)
);

create table if not exists public.ac_guide_meta(
  k text primary key,
  v text
);

alter table public.ac_guide_chapters enable row level security;
alter table public.ac_guide_items enable row level security;
alter table public.ac_guide_checks enable row level security;
alter table public.ac_guide_meta enable row level security;

-- ---------- קריאה פתוחה ----------
create or replace function public.ac_guide_get() returns jsonb
language sql stable security definer set search_path=public as $$
  select jsonb_build_object(
    'chapters',coalesce((select jsonb_agg(to_jsonb(c) order by c.sort,c.k) from ac_guide_chapters c),'[]'),
    'items',coalesce((select jsonb_agg(to_jsonb(i) order by i.sort,i.id) from ac_guide_items i),'[]'),
    'meta',coalesce((select jsonb_object_agg(k,v) from ac_guide_meta),'{}'),
    'updated',(select max(updated_at) from (select updated_at from ac_guide_items union all select updated_at from ac_guide_chapters) u)
  );
$$;

-- למי שיש מפתח: רשימת האתרים לבחירת תיק
create or replace function public.ac_guide_sites(p_key text) returns jsonb
language plpgsql stable security definer set search_path=public as $$
begin perform ac_check(p_key);
 return coalesce((select jsonb_agg(jsonb_build_object('permit_no',permit_no,'address',address,'ptype',ptype,'stage',stage) order by created_at desc) from ac_sites),'[]');
end $$;

-- ---------- צ'קליסט ----------
create or replace function public.ac_guide_label(p_key text, p_fix text, p_label text) returns text
language plpgsql stable security definer set search_path=public as $$
declare pn text;
begin
  if p_fix is not null and p_fix<>'' then
    select permit_no into pn from ac_sites where fix_token::text=p_fix;
    if pn is null then raise exception 'קישור האתר לא תקין'; end if;
    return pn;
  end if;
  perform ac_check(p_key);
  if coalesce(trim(p_label),'')='' then raise exception 'חסר שם תיק'; end if;
  return trim(p_label);
end $$;

create or replace function public.ac_guide_checks_get(p_key text, p_fix text, p_label text) returns jsonb
language plpgsql stable security definer set search_path=public as $$
declare lb text := ac_guide_label(p_key,p_fix,p_label);
begin
  return jsonb_build_object('label',lb,
    'site',(select jsonb_build_object('permit_no',permit_no,'address',address,'ptype',ptype) from ac_sites where permit_no=lb),
    'checks',coalesce((select jsonb_object_agg(item_id::text,jsonb_build_object('ok',ok,'note',note,'by',by_whom,'at',updated_at)) from ac_guide_checks where label=lb),'{}'));
end $$;

create or replace function public.ac_guide_check_set(p_key text, p_fix text, p_label text, p_item bigint, p_ok boolean, p_note text) returns jsonb
language plpgsql security definer set search_path=public as $$
declare lb text := ac_guide_label(p_key,p_fix,p_label);
begin
  insert into ac_guide_checks(label,item_id,ok,note,by_whom,updated_at)
  values(lb,p_item,coalesce(p_ok,false),nullif(trim(p_note),''),case when coalesce(p_fix,'')<>'' then 'מנהל העבודה' else 'עירייה' end,now())
  on conflict(label,item_id) do update set ok=excluded.ok,note=excluded.note,by_whom=excluded.by_whom,updated_at=now();
  return '{"ok":true}';
end $$;

-- ---------- עריכת המסמך ----------
create or replace function public.ac_guide_item_save(p_key text, it jsonb) returns jsonb
language plpgsql security definer set search_path=public as $$
declare nid bigint;
begin
  perform ac_check(p_key);
  if coalesce(trim(it->>'txt'),'')='' then raise exception 'הסעיף ריק'; end if;
  if coalesce(it->>'id','')<>'' then
    update ac_guide_items set txt=trim(it->>'txt'),src=coalesce(nullif(it->>'src',''),src),gate=coalesce(nullif(it->>'gate',''),gate),
      who=coalesce(nullif(it->>'who',''),who),sizes=coalesce(nullif(it->>'sizes',''),sizes),ch=coalesce(nullif(it->>'ch',''),ch),updated_at=now()
    where id=(it->>'id')::bigint;
    nid:=(it->>'id')::bigint;
  else
    insert into ac_guide_items(ch,sort,txt,src,gate,who,sizes)
    values(it->>'ch',coalesce((select max(sort)+1 from ac_guide_items where ch=it->>'ch'),1),trim(it->>'txt'),coalesce(nullif(it->>'src',''),'A'),
           coalesce(nullif(it->>'gate',''),'run'),coalesce(nullif(it->>'who',''),'dev'),coalesce(nullif(it->>'sizes',''),'SML'))
    returning id into nid;
  end if;
  return jsonb_build_object('ok',true,'id',nid);
end $$;

create or replace function public.ac_guide_item_delete(p_key text, p_id bigint) returns jsonb
language plpgsql security definer set search_path=public as $$
begin perform ac_check(p_key); delete from ac_guide_items where id=p_id; return '{"ok":true}'; end $$;

create or replace function public.ac_guide_item_move(p_key text, p_id bigint, p_dir int) returns jsonb
language plpgsql security definer set search_path=public as $$
declare me record; other record;
begin
  perform ac_check(p_key);
  select * into me from ac_guide_items where id=p_id;
  if p_dir<0 then select * into other from ac_guide_items where ch=me.ch and (sort,id)<(me.sort,me.id) order by sort desc,id desc limit 1;
  else select * into other from ac_guide_items where ch=me.ch and (sort,id)>(me.sort,me.id) order by sort,id limit 1; end if;
  if other.id is null then return '{"ok":true}'; end if;
  update ac_guide_items set sort=case when id=me.id then other.sort else me.sort end where id in (me.id,other.id);
  if me.sort=other.sort then update ac_guide_items set sort=sort+(case when id=me.id then p_dir else 0 end) where id=me.id; end if;
  return '{"ok":true}';
end $$;

create or replace function public.ac_guide_chapter_save(p_key text, c jsonb) returns jsonb
language plpgsql security definer set search_path=public as $$
begin
  perform ac_check(p_key);
  if coalesce(trim(c->>'title'),'')='' then raise exception 'חסרה כותרת'; end if;
  insert into ac_guide_chapters(k,sort,title,insight)
  values(coalesce(nullif(c->>'k',''),'c'||floor(extract(epoch from now()))::text),coalesce((c->>'sort')::int,(select coalesce(max(sort),0)+1 from ac_guide_chapters)),trim(c->>'title'),nullif(trim(c->>'insight'),''))
  on conflict(k) do update set title=excluded.title,insight=excluded.insight,updated_at=now();
  return '{"ok":true}';
end $$;

create or replace function public.ac_guide_meta_save(p_key text, m jsonb) returns jsonb
language plpgsql security definer set search_path=public as $$
declare r record;
begin perform ac_check(p_key);
 for r in select key,value from jsonb_each_text(m) loop
   insert into ac_guide_meta(k,v) values(r.key,r.value) on conflict(k) do update set v=excluded.v;
 end loop; return '{"ok":true}'; end $$;

-- ---------- שליחה במייל דרך הדואר היוצא ----------
create or replace function public.ac_guide_send(p_key text, p_to text, p_name text, p_subj text, p_body text, p_label text) returns jsonb
language plpgsql security definer set search_path=public as $$
begin
  perform ac_check(p_key);
  if coalesce(p_to,'') !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'כתובת מייל לא תקינה'; end if;
  insert into ac_outbox(permit_no,template,role,role_title,to_email,subj,body)
  values(nullif(p_label,''),'guide','ext',coalesce(nullif(trim(p_name),''),p_to),lower(trim(p_to)),left(p_subj,200),p_body);
  perform ac_log(nullif(p_label,''),'guide','מסמך ההנחיות נשלח',jsonb_build_object('to',p_to));
  return jsonb_build_object('ok',true,'mode',ac_s('send_mode'));
end $$;

-- ---------- עריכת תבניות המייל ----------
create or replace function public.ac_templates_get(p_key text) returns jsonb
language plpgsql stable security definer set search_path=public as $$
begin perform ac_check(p_key);
 return coalesce((select jsonb_agg(to_jsonb(t) order by n) from ac_templates t),'[]'); end $$;

create or replace function public.ac_template_save(p_key text, t jsonb) returns jsonb
language plpgsql security definer set search_path=public as $$
begin
  perform ac_check(p_key);
  if coalesce(trim(t->>'subj'),'')='' or coalesce(trim(t->>'body'),'')='' then raise exception 'נושא וגוף לא יכולים להיות ריקים'; end if;
  update ac_templates set subj=t->>'subj',body=t->>'body',title=coalesce(nullif(t->>'title',''),title) where id=t->>'id';
  if not found then raise exception 'תבנית לא נמצאה'; end if;
  return '{"ok":true}';
end $$;

-- ---------- אנשי קשר: שדות חדשים ----------
create or replace function public.ac_contact_save(p_key text, c jsonb) returns jsonb
language plpgsql security definer set search_path=public as $$
declare nid bigint;
begin
  perform ac_check(p_key);
  if (c->>'id') is not null and (c->>'id')<>'' then
    update ac_contacts set role=c->>'role',title=c->>'title',sub=c->>'sub',email=nullif(trim(c->>'email'),''),phone=c->>'phone',rova=nullif(c->>'rova',''),
      active=coalesce((c->>'active')::boolean,true),person=nullif(trim(c->>'person'),''),src=coalesce(c->>'src',src),verified=coalesce((c->>'verified')::boolean,verified)
    where id=(c->>'id')::bigint;
    nid := (c->>'id')::bigint;
  else
    insert into ac_contacts(role,title,sub,email,phone,rova,sort,person,src,verified)
    values(c->>'role',c->>'title',c->>'sub',nullif(trim(c->>'email'),''),c->>'phone',nullif(c->>'rova',''),coalesce((c->>'sort')::int,50),nullif(trim(c->>'person'),''),c->>'src',coalesce((c->>'verified')::boolean,false))
    returning id into nid;
  end if;
  return jsonb_build_object('ok',true,'id',nid);
end $$;

revoke all on function public.ac_guide_label(text,text,text) from public, anon, authenticated;
