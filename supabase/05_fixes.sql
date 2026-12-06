-- תיקונים אחרי הבדיקה
alter function public.ac_fmt_date(date) set search_path=public;
alter function public.ac_conditions() set search_path=public;

-- ניקוי נתוני הדוגמה
create or replace function public.ac_demo_clear(p_key text) returns jsonb
language plpgsql security definer set search_path=public as $$
declare n int;
begin
  perform ac_check(p_key);
  delete from ac_outbox where permit_no in (select permit_no from ac_sites where demo) or (permit_no is null and status<>'sent');
  delete from ac_events where permit_no in (select permit_no from ac_sites where demo) or permit_no is null;
  delete from ac_sites where demo; get diagnostics n = row_count;
  return jsonb_build_object('ok',true,'sites',n);
end $$;

-- מפתח עורך נוצר ידנית, ולא נשמר בריפו:
-- insert into ac_editor_keys(key,label) values (encode(extensions.gen_random_bytes(12),'hex'),'<שם>');
