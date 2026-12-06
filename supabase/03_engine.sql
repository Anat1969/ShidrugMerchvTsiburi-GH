-- שעון האתר: מנוע הכללים
-- אירוע נכנס דרך פונקציה, הכלל נבדק, והודעות נכתבות לדואר היוצא. המתזמן בודק שעונים, והשולח שולח.

-- ---------- עזר ----------
create or replace function public.ac_p(p_k text) returns numeric
language sql stable security definer set search_path=public as
$$ select coalesce(nullif(v,''),'0')::numeric from ac_settings where k=p_k $$;

create or replace function public.ac_s(p_k text) returns text
language sql stable security definer set search_path=public as
$$ select v from ac_settings where k=p_k $$;

create or replace function public.ac_check(p_key text) returns void
language plpgsql stable security definer set search_path=public as $$
begin
  if p_key is null or not exists(select 1 from ac_editor_keys where key=p_key) then
    raise exception 'מפתח עורך לא תקין';
  end if;
end $$;

create or replace function public.ac_fmt_date(d date) returns text
language sql immutable as $$ select case when d is null then null else to_char(d,'DD.MM.YYYY') end $$;

create or replace function public.ac_log(p_permit text, p_type text, p_title text, p_payload jsonb default '{}')
returns void language sql security definer set search_path=public as
$$ insert into ac_events(permit_no,type,title,payload) values(p_permit,p_type,p_title,coalesce(p_payload,'{}')) $$;

-- ---------- רינדור ----------
create or replace function public.ac_render(p_t text, p_vars jsonb) returns text
language plpgsql stable security definer set search_path=public as $$
declare r record; t text := p_t; m text;
begin
  for r in select k,v from ac_settings where k in ('notify','radius','seg','fence','fix','comp','gravel') loop
    t := replace(t,'{{'||r.k||'}}',r.v);
  end loop;
  for r in select key,value from jsonb_each_text(coalesce(p_vars,'{}')) loop
    if r.value is not null and r.value<>'' then t := replace(t,'[['||r.key||']]',r.value); end if;
  end loop;
  loop
    m := (regexp_match(t,'\[\[([^\]]+)\]\]'))[1];
    exit when m is null;
    t := replace(t,'[['||m||']]','('||replace(m,'_',' ')||': לא הוזן)');
  end loop;
  return t;
end $$;

create or replace function public.ac_site_vars(p_permit text) returns jsonb
language plpgsql stable security definer set search_path=public as $$
declare s ac_sites; base text := ac_s('base_url');
begin
  select * into s from ac_sites where permit_no=p_permit;
  if not found then return jsonb_build_object('קישור_לכרטיס',base||'/tool.html'); end if;
  return jsonb_strip_nulls(jsonb_build_object(
    'מספר_היתר',s.permit_no,'כתובת',s.address,'רובע',s.rova,'מקטע',s.segment,
    'סוג_פרויקט',s.ptype,'יזם',s.developer,'קבלן',s.contractor,
    'שם_מנהל_עבודה',s.foreman_name,'טלפון_מנהל_עבודה',s.foreman_phone,'טלפון_נציג_פניות',s.pr_phone,
    'תאריך_התחלה',ac_fmt_date(s.start_date),'תאריך_סיום',ac_fmt_date(s.end_date),
    'קישור_לתוכנית',s.plan_url,'תיאור_מעבר',s.walk_route,'תשתיות_בתחום',s.infra_note,
    'מוסד',s.near_edu,'מרחק',s.edu_distance::text,
    'קישור_לכרטיס',base||'/tool.html#site='||s.permit_no,
    'קישור_תוקן',base||'/tool.html?fix='||s.fix_token,
    'קישור_למפרט',base||'/index.html#s3',
    'קישור_לתיעוד',base||'/tool.html#site='||s.permit_no
  ));
end $$;

-- ---------- פליטת הודעות ----------
create or replace function public.ac_emit(p_permit text, p_tpl text, p_roles text[] default null, p_extra jsonb default '{}')
returns int language plpgsql security definer set search_path=public as $$
declare tp ac_templates; s ac_sites; vars jsonb; r text; c record; n int := 0; subj text; body text; sig text;
begin
  select * into tp from ac_templates where id=p_tpl;
  if not found then return 0; end if;
  select * into s from ac_sites where permit_no=p_permit;
  vars := ac_site_vars(p_permit) || coalesce(p_extra,'{}');
  sig := E'\n\nשעון האתר · מנהלת התחדשות עירונית, עיריית אשדוד\nהודעה אוטומטית. כרטיס האתר: [[קישור_לכרטיס]]';
  subj := ac_render(tp.subj, vars);
  body := ac_render(tp.body||sig, vars);
  foreach r in array coalesce(p_roles, tp.roles) loop
    if r='dev' then
      insert into ac_outbox(permit_no,template,role,role_title,to_email,subj,body) values(p_permit,p_tpl,r,'יזם',s.developer_email,subj,body); n:=n+1;
    elsif r='fore' then
      insert into ac_outbox(permit_no,template,role,role_title,to_email,subj,body) values(p_permit,p_tpl,r,'מנהל עבודה',s.foreman_email,subj,body); n:=n+1;
    elsif r='res' then
      insert into ac_outbox(permit_no,template,role,role_title,to_email,subj,body) values(p_permit,p_tpl,r,'פונה',nullif(p_extra->>'resident_email',''),subj,body); n:=n+1;
    else
      for c in select * from ac_contacts where role=r and active and (rova is null or rova='' or s.rova is null or rova=s.rova) order by (rova is null or rova='') loop
        insert into ac_outbox(permit_no,template,role,role_title,to_email,subj,body) values(p_permit,p_tpl,r,c.title||coalesce(' '||nullif(c.rova,''),''),nullif(c.email,''),subj,body); n:=n+1;
        exit when r='rova' and c.rova is not null and c.rova<>'';
      end loop;
    end if;
  end loop;
  return n;
end $$;

-- ---------- אירוע 1: היתר ניתן ----------
create or replace function public.ac_permit_issued(p_key text, d jsonb) returns jsonb
language plpgsql security definer set search_path=public as $$
declare pn text := trim(d->>'permit_no');
begin
  perform ac_check(p_key);
  if pn is null or pn='' or coalesce(d->>'address','')='' then raise exception 'חסר מספר היתר או כתובת'; end if;
  insert into ac_sites(permit_no,address,rova,segment,ptype,developer,developer_email,contractor,start_date,demo)
  values(pn,d->>'address',d->>'rova',d->>'segment',coalesce(nullif(d->>'ptype',''),'M'),d->>'developer',d->>'developer_email',d->>'contractor',
         nullif(d->>'start_date','')::date,coalesce((d->>'demo')::boolean,false));
  perform ac_log(pn,'e1','היתר ניתן',d);
  perform ac_emit(pn,'m1'); perform ac_emit(pn,'m2');
  return jsonb_build_object('ok',true,'permit_no',pn);
end $$;

-- ---------- אירוע 2, 3, 4: טופס 2 אושר ----------
create or replace function public.ac_form2(p_key text, p_permit text, d jsonb) returns jsonb
language plpgsql security definer set search_path=public as $$
declare s ac_sites; cnt int; out jsonb := '{}';
begin
  perform ac_check(p_key);
  update ac_sites set
    stage='form2',
    start_date=coalesce(nullif(d->>'start_date','')::date,start_date),
    end_date=coalesce(nullif(d->>'end_date','')::date,end_date),
    foreman_name=coalesce(nullif(d->>'foreman_name',''),foreman_name),
    foreman_phone=coalesce(nullif(d->>'foreman_phone',''),foreman_phone),
    foreman_email=coalesce(nullif(d->>'foreman_email',''),foreman_email),
    pr_phone=coalesce(nullif(d->>'pr_phone',''),pr_phone),
    plan_url=coalesce(nullif(d->>'plan_url',''),plan_url),
    walk_route=coalesce(nullif(d->>'walk_route',''),walk_route),
    infra_note=coalesce(nullif(d->>'infra_note',''),infra_note),
    segment=coalesce(nullif(d->>'segment',''),segment),
    near_edu=coalesce(nullif(d->>'near_edu',''),near_edu),
    edu_distance=coalesce(nullif(d->>'edu_distance','')::int,edu_distance)
  where permit_no=p_permit returning * into s;
  if not found then raise exception 'אין אתר עם מספר ההיתר הזה'; end if;
  perform ac_log(p_permit,'e2','התארגנות אושרה (טופס 2)',d);
  perform ac_emit(p_permit,'m3'); perform ac_emit(p_permit,'m4'); perform ac_emit(p_permit,'m5'); perform ac_emit(p_permit,'m6');
  -- אירוע 3: ליד מוסד חינוך
  if s.edu_distance is not null and s.edu_distance <= ac_p('radius') then
    perform ac_log(p_permit,'e3','ליד מוסד חינוך',jsonb_build_object('מוסד',s.near_edu,'מרחק',s.edu_distance));
    perform ac_emit(p_permit,'m7',null,jsonb_build_object('מועד_תיאום',coalesce(nullif(d->>'edu_meeting',''),'יתואם מול המוסד, לפני תחילת העבודות')));
    out := out || '{"e3":true}';
  end if;
  -- אירוע 4: מקטע עומס
  if coalesce(s.segment,'')<>'' then
    select count(*) into cnt from ac_sites where segment=s.segment and stage in ('form2','fenced','building');
    if cnt >= ac_p('seg') then
      perform ac_log(p_permit,'e4','מקטע עומס',jsonb_build_object('מקטע',s.segment,'אתרים',cnt));
      perform ac_emit(p_permit,'m8',null,jsonb_build_object('מספר_אתרים',cnt::text,'קישור_למקטע',ac_s('base_url')||'/tool.html#seg='||s.segment));
      out := out || '{"e4":true}';
    end if;
  end if;
  return jsonb_build_object('ok',true) || out;
end $$;

-- ---------- גדר הוקמה, עלייה לקרקע ----------
create or replace function public.ac_fence_up(p_key text, p_permit text, p_date date) returns jsonb
language plpgsql security definer set search_path=public as $$
begin
  perform ac_check(p_key);
  update ac_sites set stage='fenced',fence_up_at=coalesce(p_date,current_date),fence_reminded=false,fence_alerted=false where permit_no=p_permit;
  perform ac_log(p_permit,'fence','הגדר הוקמה',jsonb_build_object('date',coalesce(p_date,current_date)));
  return '{"ok":true}';
end $$;

create or replace function public.ac_ground(p_key text, p_permit text, p_date date) returns jsonb
language plpgsql security definer set search_path=public as $$
begin
  perform ac_check(p_key);
  update ac_sites set stage='building',ground_at=coalesce(p_date,current_date) where permit_no=p_permit;
  perform ac_log(p_permit,'ground','עלייה לקרקע',jsonb_build_object('date',coalesce(p_date,current_date)));
  return '{"ok":true}';
end $$;

-- ---------- אירוע 6 ו-7: ביקורת וממצאים ----------
create or replace function public.ac_conditions() returns text[] language sql immutable as $$
 select array[
  'רצועת הליכה 1.3 מ'' פנויה ורציפה',
  'גדר מדברת קשיחה, שערים נפתחים פנימה',
  'גגון 1.5 מ'' בכל כניסה פעילה',
  'תאורת מעבר פועלת משקיעה עד זריחה',
  'פיגומים עטופים ומדרכה נקייה',
  'הליכה על מצעים בלי ריצוף: עד 7 ימים',
  'שלט עם מספר היתר ואנשי קשר 24/7',
  'כיסוי בורות ורמפות לפי המפרט'] $$;

create or replace function public.ac_inspect(p_key text, p_permit text, p_inspector text, p_c jsonb, p_note text default null)
returns jsonb language plpgsql security definer set search_path=public as $$
declare conds text[] := ac_conditions(); i int; ok int := 0; sc int; lst text := ''; due timestamptz := now() + make_interval(hours => ac_p('fix')::int); nf int := 0; nt text;
begin
  perform ac_check(p_key);
  for i in 1..8 loop
    if coalesce((p_c->>('c'||i))::boolean,false) then ok := ok+1;
    else
      nt := nullif(p_c->>('n'||i),'');
      insert into ac_findings(permit_no,source,condition,note,due_at) values(p_permit,'inspection',conds[i],nt,due);
      lst := lst || '- ' || conds[i] || coalesce(': '||nt,'') || E'\n'; nf := nf+1;
    end if;
  end loop;
  sc := round(ok*100.0/8);
  insert into ac_inspections(permit_no,inspector,c,score,note) values(p_permit,p_inspector,p_c,sc,p_note);
  update ac_sites set score=sc where permit_no=p_permit;
  perform ac_log(p_permit,'e6','ביקורת שטח',jsonb_build_object('score',sc,'inspector',p_inspector,'findings',nf));
  if nf>0 then
    perform ac_log(p_permit,'e7','ממצאים בביקורת',jsonb_build_object('count',nf));
    perform ac_emit(p_permit,'m11',null,jsonb_build_object(
      'ממצאים_עם_תמונות',rtrim(lst,E'\n'),'תאריך_ביקורת',to_char(now() at time zone 'Asia/Jerusalem','DD.MM.YYYY'),
      'מועד_תיקון',to_char(due at time zone 'Asia/Jerusalem','DD.MM.YYYY HH24:MI')));
  end if;
  return jsonb_build_object('ok',true,'score',sc,'findings',nf);
end $$;

-- ---------- אירוע 8: פנייה במוקד ----------
create or replace function public.ac_complaint(p_key text, p_permit text, p_text text, p_ref text default null, p_resident_email text default null)
returns jsonb language plpgsql security definer set search_path=public as $$
declare due timestamptz := now() + make_interval(hours => ac_p('comp')::int); ref text := coalesce(nullif(p_ref,''),'106-'||to_char(now(),'MMDDHH24MI')); ex jsonb;
begin
  perform ac_check(p_key);
  insert into ac_findings(permit_no,source,condition,note,due_at) values(p_permit,'complaint','פנייה במוקד '||ref,p_text,due);
  perform ac_log(p_permit,'e8','פנייה במוקד',jsonb_build_object('ref',ref,'text',p_text));
  ex := jsonb_build_object('מספר_פנייה',ref,'תוכן_הפנייה',p_text,'מועד_סגירה',to_char(due at time zone 'Asia/Jerusalem','DD.MM.YYYY HH24:MI'),'resident_email',coalesce(p_resident_email,''));
  perform ac_emit(p_permit,'m13',null,ex);
  if coalesce(p_resident_email,'')<>'' then perform ac_emit(p_permit,'m14',null,ex); end if;
  return jsonb_build_object('ok',true,'ref',ref);
end $$;

-- ---------- קנס: החתימה האנושית ----------
create or replace function public.ac_fine(p_key text, p_finding bigint, p_amount numeric) returns jsonb
language plpgsql security definer set search_path=public as $$
declare f ac_findings;
begin
  perform ac_check(p_key);
  update ac_findings set fine_amount=p_amount,fined_at=now() where id=p_finding returning * into f;
  perform ac_log(f.permit_no,'fine','קנס נחתם',jsonb_build_object('finding',p_finding,'amount',p_amount));
  return '{"ok":true}';
end $$;

create or replace function public.ac_fine_paid(p_key text, p_finding bigint) returns jsonb
language plpgsql security definer set search_path=public as $$
declare f ac_findings;
begin
  perform ac_check(p_key);
  update ac_findings set paid_at=now() where id=p_finding returning * into f;
  perform ac_log(f.permit_no,'paid','קנס שולם',jsonb_build_object('finding',p_finding));
  return '{"ok":true}';
end $$;

-- ---------- תיקון מצד מנהל העבודה, בלי מפתח, עם טוקן האתר ----------
create or replace function public.ac_fix_info(p_token uuid) returns jsonb
language sql stable security definer set search_path=public as $$
 select jsonb_build_object('address',s.address,'permit_no',s.permit_no,
   'findings',coalesce((select jsonb_agg(jsonb_build_object('id',f.id,'condition',f.condition,'note',f.note,'due_at',f.due_at) order by f.id)
     from ac_findings f where f.permit_no=s.permit_no and f.fixed_at is null),'[]'))
 from ac_sites s where s.fix_token=p_token $$;

create or replace function public.ac_fix(p_token uuid, p_finding bigint, p_note text) returns jsonb
language plpgsql security definer set search_path=public as $$
declare pn text;
begin
  select permit_no into pn from ac_sites where fix_token=p_token;
  if pn is null then raise exception 'קישור לא תקין'; end if;
  update ac_findings set fixed_at=now(),fix_note=p_note where id=p_finding and permit_no=pn and fixed_at is null;
  if not found then raise exception 'הממצא כבר סגור'; end if;
  perform ac_log(pn,'fixed','ממצא תוקן',jsonb_build_object('finding',p_finding,'note',p_note));
  return '{"ok":true}';
end $$;

-- ---------- אירוע 9: בקשת טופס 4 ----------
create or replace function public.ac_form4(p_key text, p_permit text, p_tour text) returns jsonb
language plpgsql security definer set search_path=public as $$
declare openf int; debt numeric; items text; blocked boolean;
begin
  perform ac_check(p_key);
  update ac_sites set stage='form4',form4_at=now() where permit_no=p_permit;
  select count(*) into openf from ac_findings where permit_no=p_permit and fixed_at is null;
  select coalesce(sum(fine_amount),0) into debt from ac_findings where permit_no=p_permit and fined_at is not null and paid_at is null;
  select string_agg('- '||condition||coalesce(': '||note,''),E'\n') into items from ac_findings where permit_no=p_permit and fixed_at is null;
  blocked := openf>0 or debt>0;
  perform ac_log(p_permit,'e9','בקשת טופס 4',jsonb_build_object('open',openf,'debt',debt,'blocked',blocked));
  perform ac_emit(p_permit,'m15',null,jsonb_build_object('מועד_סיור',coalesce(nullif(p_tour,''),'תוך 7 ימים')));
  perform ac_emit(p_permit,'m16',null,jsonb_build_object(
    'מצב_בקשה',case when blocked then 'חסומה עד סגירת הפריטים' else 'אין פריטים פתוחים' end,
    'פריטים_פתוחים',coalesce('פריטים פתוחים:'||E'\n'||items,'אין ממצאים פתוחים.'),
    'יתרת_קנסות',to_char(debt,'FM999,999,990'),
    'קישור_לתשלום','קישור התשלום העירוני'));
  return jsonb_build_object('ok',true,'blocked',blocked,'open',openf,'debt',debt);
end $$;

create or replace function public.ac_close(p_key text, p_permit text) returns jsonb
language plpgsql security definer set search_path=public as $$
begin
  perform ac_check(p_key);
  update ac_sites set stage='closed' where permit_no=p_permit;
  perform ac_log(p_permit,'closed','השבה אושרה בסיור, האתר נסגר','{}');
  return '{"ok":true}';
end $$;
