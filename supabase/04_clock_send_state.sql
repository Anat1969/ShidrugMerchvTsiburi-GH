-- שעון האתר: המתזמן, השולח, ומצב הכלי

-- ---------- המתזמן: רץ כל 15 דקות ----------
create or replace function public.ac_tick() returns jsonb
language plpgsql security definer set search_path=public as $$
declare s record; f record; days int; fw int := ac_p('fence')::int; n_rem int:=0; n_al int:=0; n_esc int:=0;
  il timestamp := now() at time zone 'Asia/Jerusalem'; lst text; cnt int; m jsonb;
begin
  -- אירוע 5: גדר בלי עבודה
  for s in select * from ac_sites where stage='fenced' and ground_at is null and fence_up_at is not null loop
    days := current_date - s.fence_up_at;
    if days >= fw-14 and not s.fence_reminded then
      perform ac_emit(s.permit_no,'m9',array['dev'],jsonb_build_object('ימים_מגידור',days::text,'תאריך_גידור',ac_fmt_date(s.fence_up_at),'תאריך_סוף_חלון',ac_fmt_date(s.fence_up_at+fw)));
      update ac_sites set fence_reminded=true where permit_no=s.permit_no;
      perform ac_log(s.permit_no,'e5','תזכורת: 14 ימים לסוף חלון הגידור',jsonb_build_object('days',days)); n_rem:=n_rem+1;
    end if;
    if days >= fw and not s.fence_alerted then
      perform ac_emit(s.permit_no,'m9',array['bp','rova'],jsonb_build_object('ימים_מגידור',days::text,'תאריך_גידור',ac_fmt_date(s.fence_up_at),'תאריך_סוף_חלון',ac_fmt_date(s.fence_up_at+fw)));
      update ac_sites set fence_alerted=true where permit_no=s.permit_no;
      perform ac_log(s.permit_no,'e5','חלון הגידור נגמר: התראה לפיקוח על הבנייה',jsonb_build_object('days',days)); n_al:=n_al+1;
    end if;
  end loop;
  -- אירוע 7: ממצא שלא תוקן בזמן
  for f in select * from ac_findings where fixed_at is null and not escalated and due_at < now() loop
    perform ac_emit(f.permit_no,'m12',null,jsonb_build_object('תאריך_ביקורת',to_char(f.created_at at time zone 'Asia/Jerusalem','DD.MM.YYYY'),'ממצא_חוזר',f.condition||coalesce(': '||f.note,''),'קישור_לקנס',ac_s('base_url')||'/tool.html#site='||f.permit_no));
    update ac_findings set escalated=true where id=f.id;
    perform ac_log(f.permit_no,'e7','לא תוקן בזמן: המלצת קנס',jsonb_build_object('finding',f.id)); n_esc:=n_esc+1;
  end loop;
  -- אירוע 6: מסלול ביקורת יומי, 07:00
  if extract(hour from il) >= 7 and coalesce(ac_s('last_route'),'') <> il::date::text then
    select count(*), string_agg(x.line,E'\n' order by x.risk desc) into cnt,lst from (
      select s2.address||' · היתר '||s2.permit_no||' · ציון סיכון '||r.risk as line, r.risk
      from ac_sites s2, lateral (select
        least(30,coalesce(current_date-(select max(created_at)::date from ac_inspections i where i.permit_no=s2.permit_no),30))
        + 10*(select count(*) from ac_findings f2 where f2.permit_no=s2.permit_no and f2.fixed_at is null)
        + case when s2.edu_distance is not null and s2.edu_distance<=ac_p('radius') then 15 else 0 end as risk) r
      where s2.stage in ('fenced','building') order by r.risk desc limit 20) x;
    if cnt>0 then
      perform ac_emit(null,'m10',null,jsonb_build_object('מספר_אתרים_במסלול',cnt::text,'רשימת_אתרים_במסלול',lst));
      perform ac_log(null,'e6','מסלול ביקורת יומי',jsonb_build_object('sites',cnt));
    end if;
    update ac_settings set v=il::date::text where k='last_route';
  end if;
  -- אירוע 10: דוח שבועי, יום ראשון 07:00
  if extract(dow from il)=0 and extract(hour from il) >= 7 and coalesce(ac_s('last_digest'),'') <> il::date::text then
    m := ac_metrics();
    perform ac_emit(null,'m17',null,m);
    perform ac_log(null,'e10','דוח שבועי',m);
    update ac_settings set v=il::date::text where k='last_digest';
  end if;
  return jsonb_build_object('reminders',n_rem,'alerts',n_al,'escalations',n_esc);
end $$;

-- ---------- המדדים ----------
create or replace function public.ac_metrics() returns jsonb
language plpgsql stable security definer set search_path=public as $$
declare a int; seg int; nt numeric; fixh numeric; over int; tours int; tours_ok int; known numeric; head text; exc text;
begin
  select count(*) into a from ac_sites where stage in ('form2','fenced','building','form4');
  select count(*) into seg from (select segment from ac_sites where stage in ('form2','fenced','building') and coalesce(segment,'')<>'' group by segment having count(*)>=ac_p('seg')) q;
  select round(avg(extract(epoch from (o.sent_at - e.created_at))/60)) into nt
    from ac_events e join ac_outbox o on o.permit_no=e.permit_no and o.template in ('m3','m4','m5','m6') and o.sent_at is not null
    where e.type='e2' and e.created_at > now()-interval '30 days';
  select round(percentile_cont(0.5) within group (order by extract(epoch from (fixed_at-created_at))/3600)::numeric,1) into fixh
    from ac_findings where fixed_at is not null and created_at > now()-interval '30 days';
  select count(*) into over from ac_sites where stage='fenced' and ground_at is null and fence_up_at is not null and current_date-fence_up_at > ac_p('fence');
  select count(*) into tours from ac_outbox where template='m15' and role='rova';
  select count(*) into tours_ok from ac_outbox where template='m15' and role='rova' and to_email is not null;
  select round(100.0*count(*) filter (where exists(select 1 from ac_outbox o where o.permit_no=f.permit_no and o.template='m4' and o.created_at<f.created_at))/nullif(count(*),0))
    into known from (select distinct on (permit_no) permit_no, created_at from ac_findings where source='complaint' order by permit_no, created_at) f;
  head := a||' אתרים פעילים, '||(select count(*) from ac_findings where fixed_at is null)||' ממצאים פתוחים';
  select string_agg(x,'; ') into exc from (
    select 'גדר בלי עבודה: '||address as x from ac_sites where stage='fenced' and ground_at is null and current_date-fence_up_at > ac_p('fence')
    union all select 'ממצא באיחור: '||s.address from ac_findings f join ac_sites s using(permit_no) where f.fixed_at is null and f.due_at<now()) q;
  return jsonb_build_object('מספר_שבוע',to_char(now(),'IW'),'כותרת_מחושבת',head,
    'אתרים_פעילים',a::text,'מקטעי_עומס',seg::text,
    'זמן_יידוע',coalesce(nt::text||' דקות','אין נתון עדיין'),
    'אחוז_מוכרים',coalesce(known::text||'%','אין פניות עדיין'),
    'זמן_תיקון',coalesce(fixh::text||' שעות','אין תיקונים עדיין'),
    'גדרות_חורגות',over::text,
    'אחוז_סיורים',case when tours=0 then 'אין סיורים עדיין' else round(100.0*tours_ok/tours)::text||'%' end,
    'חריגות',coalesce(exc,'אין'));
end $$;

-- ---------- השולח: רץ כל 5 דקות ----------
create or replace function public.ac_send_pending() returns jsonb
language plpgsql security definer set search_path=public, extensions as $$
declare mode text := ac_s('send_mode'); api text; o record; to_addr text; subj text; resp extensions.http_response; sent int:=0; failed int:=0;
begin
  if mode not in ('test','live') then return jsonb_build_object('mode',mode,'sent',0); end if;
  select decrypted_secret into api from vault.decrypted_secrets where name='ac_resend_api_key' limit 1;
  if api is null then return jsonb_build_object('mode',mode,'error','אין מפתח שליחה'); end if;
  for o in select * from ac_outbox where status='pending' order by id limit 20 loop
    if mode='test' then
      to_addr := nullif(ac_s('test_to'),''); subj := '[ניסיון · אל '||o.role_title||'] '||o.subj;
      if to_addr is null then return jsonb_build_object('mode',mode,'error','אין כתובת לניסיון'); end if;
    else
      to_addr := o.to_email; subj := o.subj;
      if to_addr is null then update ac_outbox set status='no_address' where id=o.id; continue; end if;
    end if;
    begin
      resp := extensions.http(('POST','https://api.resend.com/emails',
        array[extensions.http_header('Authorization','Bearer '||api)],'application/json',
        jsonb_build_object('from',ac_s('from_addr'),'to',jsonb_build_array(to_addr),'subject',subj,'text',o.body)::text)::extensions.http_request);
      if resp.status between 200 and 299 then
        update ac_outbox set status='sent',sent_at=now(),error=null where id=o.id; sent:=sent+1;
      else
        update ac_outbox set status='failed',error=left(resp.content,300) where id=o.id; failed:=failed+1;
      end if;
    exception when others then
      update ac_outbox set status='failed',error=left(sqlerrm,300) where id=o.id; failed:=failed+1;
    end;
  end loop;
  return jsonb_build_object('mode',mode,'sent',sent,'failed',failed);
end $$;

-- ---------- מצב הכלי, לקריאה אחת ----------
create or replace function public.ac_state(p_key text) returns jsonb
language plpgsql stable security definer set search_path=public as $$
begin
  perform ac_check(p_key);
  return jsonb_build_object(
    'sites',coalesce((select jsonb_agg(to_jsonb(s) - 'fix_token' || jsonb_build_object(
        'open',(select count(*) from ac_findings f where f.permit_no=s.permit_no and f.fixed_at is null),
        'late',(select count(*) from ac_findings f where f.permit_no=s.permit_no and f.fixed_at is null and f.due_at<now()),
        'debt',(select coalesce(sum(fine_amount),0) from ac_findings f where f.permit_no=s.permit_no and f.fined_at is not null and f.paid_at is null),
        'last_insp',(select max(created_at) from ac_inspections i where i.permit_no=s.permit_no),
        'fence_left',case when s.stage='fenced' and s.ground_at is null and s.fence_up_at is not null then ac_p('fence')::int-(current_date-s.fence_up_at) end,
        'seg_count',(select count(*) from ac_sites x where coalesce(s.segment,'')<>'' and x.segment=s.segment and x.stage in ('form2','fenced','building'))
      ) order by s.created_at desc) from ac_sites s),'[]'),
    'findings',coalesce((select jsonb_agg(to_jsonb(f) order by f.id desc) from ac_findings f),'[]'),
    'events',coalesce((select jsonb_agg(to_jsonb(e) order by e.id desc) from (select * from ac_events order by id desc limit 300) e),'[]'),
    'outbox',coalesce((select jsonb_agg(to_jsonb(o) order by o.id desc) from (select * from ac_outbox order by id desc limit 300) o),'[]'),
    'contacts',coalesce((select jsonb_agg(to_jsonb(c) order by c.sort,c.id) from ac_contacts c),'[]'),
    'settings',(select jsonb_object_agg(k,v) from ac_settings),
    'has_key',exists(select 1 from vault.decrypted_secrets where name='ac_resend_api_key'),
    'conditions',to_jsonb(ac_conditions()),
    'templates',coalesce((select jsonb_agg(jsonb_build_object('id',id,'n',n,'title',title,'roles',roles) order by n) from ac_templates),'[]'),
    'counts',jsonb_build_object('pending',(select count(*) from ac_outbox where status='pending'),'sent',(select count(*) from ac_outbox where status='sent'))
  );
end $$;

create or replace function public.ac_site_fix_link(p_key text, p_permit text) returns text
language plpgsql stable security definer set search_path=public as $$
begin perform ac_check(p_key);
 return (select ac_s('base_url')||'/tool.html?fix='||fix_token from ac_sites where permit_no=p_permit); end $$;

-- ---------- ניהול: אנשי קשר, הגדרות, מפתח שליחה ----------
create or replace function public.ac_contact_save(p_key text, c jsonb) returns jsonb
language plpgsql security definer set search_path=public as $$
declare nid bigint;
begin
  perform ac_check(p_key);
  if (c->>'id') is not null and (c->>'id')<>'' then
    update ac_contacts set role=c->>'role',title=c->>'title',sub=c->>'sub',email=nullif(trim(c->>'email'),''),phone=c->>'phone',rova=nullif(c->>'rova',''),active=coalesce((c->>'active')::boolean,true) where id=(c->>'id')::bigint;
    nid := (c->>'id')::bigint;
  else
    insert into ac_contacts(role,title,sub,email,phone,rova,sort) values(c->>'role',c->>'title',c->>'sub',nullif(trim(c->>'email'),''),c->>'phone',nullif(c->>'rova',''),coalesce((c->>'sort')::int,50)) returning id into nid;
  end if;
  return jsonb_build_object('ok',true,'id',nid);
end $$;

create or replace function public.ac_contact_delete(p_key text, p_id bigint) returns jsonb
language plpgsql security definer set search_path=public as $$
begin perform ac_check(p_key); delete from ac_contacts where id=p_id; return '{"ok":true}'; end $$;

create or replace function public.ac_settings_save(p_key text, s jsonb) returns jsonb
language plpgsql security definer set search_path=public as $$
declare r record;
begin
  perform ac_check(p_key);
  for r in select key,value from jsonb_each_text(s) loop
    if r.key in ('notify','radius','seg','fence','fix','comp','send_mode','test_to','from_addr','base_url') then
      update ac_settings set v=r.value where k=r.key;
    end if;
  end loop;
  return '{"ok":true}';
end $$;

create or replace function public.ac_set_send_key(p_key text, p_api text) returns jsonb
language plpgsql security definer set search_path=public, vault as $$
declare sid uuid;
begin
  perform ac_check(p_key);
  select id into sid from vault.secrets where name='ac_resend_api_key';
  if coalesce(p_api,'')='' then
    if sid is not null then delete from vault.secrets where id=sid; end if;
  elsif sid is null then perform vault.create_secret(p_api,'ac_resend_api_key','שעון האתר: מפתח Resend');
  else perform vault.update_secret(sid,p_api); end if;
  return '{"ok":true}';
end $$;

-- שחרור הודעות שממתינות בלי לשלוח (מצב כבוי): סימון "מוחזק"
create or replace function public.ac_hold_pending(p_key text) returns jsonb
language plpgsql security definer set search_path=public as $$
begin perform ac_check(p_key); update ac_outbox set status='held' where status='pending'; return '{"ok":true}'; end $$;

create or replace function public.ac_run_now(p_key text) returns jsonb
language plpgsql security definer set search_path=public as $$
begin perform ac_check(p_key); return jsonb_build_object('tick',ac_tick(),'send',ac_send_pending()); end $$;

-- ---------- הרשאות: anon מריץ רק את פונקציות הממשק ----------
revoke all on function public.ac_emit(text,text,text[],jsonb) from public, anon, authenticated;
revoke all on function public.ac_tick() from public, anon, authenticated;
revoke all on function public.ac_send_pending() from public, anon, authenticated;
revoke all on function public.ac_metrics() from public, anon, authenticated;
revoke all on function public.ac_log(text,text,text,jsonb) from public, anon, authenticated;
revoke all on function public.ac_render(text,jsonb) from public, anon, authenticated;
revoke all on function public.ac_site_vars(text) from public, anon, authenticated;
revoke all on function public.ac_p(text) from public, anon, authenticated;
revoke all on function public.ac_s(text) from public, anon, authenticated;

-- ---------- תזמון ----------
select cron.unschedule(jobid) from cron.job where jobname in ('ac_tick','ac_send');
select cron.schedule('ac_tick','*/15 * * * *','select public.ac_tick()');
select cron.schedule('ac_send','*/5 * * * *','select public.ac_send_pending()');
