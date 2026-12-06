-- אנשי קשר מאתר עיריית אשדוד (6.12.2026). נאספו ממקטעי חיפוש של דפים רשמיים ומסמכי PDF של העירייה,
-- כי האתר עצמו לא נפתח ישירות. חלק מהדפים ישנים. הכול נטען כ"לא אומת" (verified=false).
-- שורה פעילה = מקבלת הודעות מהמנוע. שורה לא פעילה = ספר טלפונים בלבד.
-- במצב שליחה "חי", הודעה לאיש קשר שלא אומת מוחזקת ולא יוצאת.

-- 1) רובע: שורה אחת יכולה לכסות כמה רבעים, מופרדים בפסיק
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
      for c in select * from ac_contacts where role=r and active
               and (rova is null or rova='' or s.rova is null or replace(s.rova,' ','') = any(string_to_array(replace(rova,' ',''),',')))
               order by (rova is null or rova='') loop
        insert into ac_outbox(permit_no,template,role,role_title,to_email,subj,body) values(p_permit,p_tpl,r,c.title||coalesce(' '||nullif(c.rova,''),''),nullif(c.email,''),subj,body); n:=n+1;
        exit when r='rova' and c.rova is not null and c.rova<>'';
      end loop;
    end if;
  end loop;
  return n;
end $$;
revoke all on function public.ac_emit(text,text,text[],jsonb) from public, anon, authenticated;

-- 2) שליחה חיה: איש קשר שלא אומת מוחזק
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
      if exists(select 1 from ac_contacts where lower(email)=lower(to_addr) and not coalesce(verified,false)) then
        update ac_outbox set status='held',error='איש הקשר עוד לא אומת בספר אנשי הקשר' where id=o.id; continue;
      end if;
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
revoke all on function public.ac_send_pending() from public, anon, authenticated;

-- 3) הנתונים
do $$
declare u_bp text:='https://www.ashdod.muni.il/he-il/אתר-העיר/הנדסה/פיקוח-בנייה/';
        u_dir text:='https://www.ashdod.muni.il/he-il/אתר-העיר/שקיפות/בעלי-תפקידים/';
        u_rova text:='https://www.ashdod.muni.il/he-il/אתר-העיר/מינהלות-הרבעים/';
        u_og text:='https://www.ashdod.muni.il/media/16515813/ (אוגדן הנחיות מידע להיתר, 29.09.2025)';
        u_fin text:='https://www.ashdod.muni.il/he-il/אתר-העיר/מינהל-הכספים/בעלי-תפקידים/';
begin
if exists(select 1 from ac_contacts where src is not null) then return; end if;

update ac_contacts set person='כרמית סיני',sub='מחלקת פיקוח על הבנייה, מינהל הנדסה. רשמי, לאימות',phone='08-8545320',email='karmitsi@ashdod.muni.il',src=u_bp where role='bp' and coalesce(rova,'')='';
update ac_contacts set sub='מחלקת פיקוח עירוני, אגף תפו"ח, ז''בוטינסקי 88. המנהל הנוכחי לא אומת',phone='08-8634864',src='https://www.ashdod.muni.il/he-il/אתר-העיר/תפעול/תברואה-פיקוח-וחניה/פיקוח-עירוני/' where role='city' and coalesce(rova,'')='';
update ac_contacts set sub='ברירת מחדל לרובע שאין לו שורה משלו' where role='rova' and coalesce(rova,'')='';
update ac_contacts set sub='מוקד 24/7. מנייד: 10681. וואטסאפ 054-8130518 (הודעות בלבד)',phone='106 / 08-8545495',email='Mokdan1@ashdod.muni.il',src='https://www.ashdod.muni.il/he-il/אתר-העיר/תפעול/מוקד-עירוני/' where role='moked' and coalesce(rova,'')='';
update ac_contacts set person='אריה מימון',sub='ראש מינהל החינוך. המייל הוא של מזכירות הלשכה',phone='08-8545400',email='galit@ashdod.muni.il',src='https://www.ashdod.muni.il/he-il/אתר-העיר/חינוך/מידע-כללי/בעלי-תפקידים-מינהל-החינוך/' where role='edu' and coalesce(rova,'')='';
update ac_contacts set title='אגף דרכים ותנועה',person='ארקדי ברובר',sub='מקור משני (ספר בעלי תפקידים ישן). מזכירות: 08-8545289',phone='08-8545288',src=u_dir where role='infra' and coalesce(rova,'')='';
update ac_contacts set person='ענת דוד שטיבלמן',sub='מינהל הנדסה. דף ישן יותר מציין אדריכל אחר',phone='08-9383347',email='anatdavids@ashdod.muni.il',src='https://www.ashdod.muni.il/he-il/אתר-העיר/הנדסה/אגפים-ומחלקות-במינהל-הנדסה/אדריכלית-העיר/' where role='arch' and coalesce(rova,'')='';
update ac_contacts set title='אגף הגבייה',person='מזל אבוטבול',sub='מנהלת אגף הגבייה. מוקד בירורים: *37222',phone='08-8545808',email='maly@ashdod.muni.il',src=u_fin where role='fin' and coalesce(rova,'')='';
update ac_contacts set person='ליאור לוי',sub='ראש מינהלת התחדשות עירונית. פניות ציבור: 08-9238706',phone='08-9238701',email='liorlev@ashdod.muni.il',src='https://www.ashdod.muni.il/he-il/אתר-העיר/הנדסה/תכנון-ובינוי-עיר/התחדשות-עירונית/' where role='ur' and coalesce(rova,'')='';
update ac_contacts set title='לשכת מנכ"ל העירייה',sub='זהות המנכ"ל הנוכחי לא אומתה. מנהלת הלשכה: 08-8545875',phone='08-8545017',src=u_dir where role='ceo' and coalesce(rova,'')='';

insert into ac_contacts(role,title,sub,person,phone,email,rova,active,sort,src,verified) values
('rova','מינהלת רובע','מקור משני, ישן','רמו ברגיג','08-6523614','remob@ashdod.muni.il','א''',true,31,u_dir,false),
('rova','מינהלת רובע','מקור משני, ישן','אורי סבח','08-6485057',null,'ב''',true,32,u_dir,false),
('rova','מינהלת רובע','דף רשמי, ייתכן שישן. חטיבת הנגב 10','יעקב ביטון','08-6586981',null,'ג''',true,33,u_rova||'מינהלת-רובע-ג/',false),
('rova','מינהלת רבעים ד''-ה''','דף רשמי, ייתכן שישן','יהודה שמעוני','08-6370166',null,'ד'',ה''',true,34,u_rova||'מינהלת-רבעים-ד-ה/',false),
('rova','מינהלת רבעים ו''-ח''','מקור משני, ישן','איציק מויאל','08-6488600',null,'ו'',ח''',true,35,u_dir,false),
('rova','מינהלת רובע ז''','דף רשמי. פקס 08-6727089','אברהם ליבוביץ''','08-6725516','rova-7@ashdod.muni.il','ז''',true,36,u_rova||'מינהלת-רובע-ז/',false),
('rova','מינהלת רבעים ט'' והמיוחד','דף רשמי. פקס 08-6466819','סמי אביטן','08-6466788',null,'ט'',המיוחד',true,37,u_rova||'מינהלת-רבעים-ט-המיוחד/',false),
('rova','מינהלת רבעים י''-י"ג','מקור משני, ישן. חופף לשורת י"א-י"ב','מיקי בן עזרי','08-6485176',null,'י'',י"ג',true,38,u_dir,false),
('rova','מינהלת רבעים י"א-י"ב','דף רשמי. פקס 08-6485071','שלומי נהון','08-6485069','shlomin@ashdod.muni.il','י"א,י"ב',true,39,u_rova||'מינהלת-רבעים-י-א-י-ב/',false),
('rova','מינהלת רבעים ט"ו-ט"ז-י"ז','דף רשמי. וואטסאפ 050-9391358. ספר בעלי התפקידים מציין ראש מינהלת אחר','מיכל גלילי תורג''מן','08-6104170','michalgalili@ashdod.muni.il','ט"ו,ט"ז,י"ז',true,40,u_rova||'מינהלת-רבעים-ט-ו-ט-ז-י-ז/',false),
('rova','מינהלת סיטי ומע"ר','דף רשמי, ייתכן שישן. ספר בעלי התפקידים מציין ראש מינהלת אחר','יעקב ביטון','08-9568348','yakovbi@ashdod.muni.il','סיטי,מע"ר',true,41,u_rova||'מינהלת-רבעים-סיטי-ומע-ר/',false),
('bp','פיקוח על הבנייה','סגנית מנהלת המחלקה','שירה אטדגי',null,'shiraa@ashdod.muni.il',null,false,12,u_bp,false),
('city','אגף תפו"ח','מנהל אגף תברואה, פיקוח וחניה','מיקי אסולין','08-8634861',null,null,false,21,'https://www.ashdod.muni.il/he-il/אתר-העיר/תפעול/תברואה-פיקוח-וחניה/',false),
('city','שיטור עירוני','מנהל המחלקה. מקור משני, ישן','דוד בן שטרית','08-9265386','davidbn@ashdod.muni.il',null,false,22,u_dir,false),
('infra','אגף תנועה','סגן מנהל אגף תנועה','יותם דהן','08-9238964','yotam@ashdod.muni.il',null,true,61,u_og,false),
('infra','מחלקת מאור ורמזורים','השיוך בין השם למייל לא ודאי','רז שרים','08-8545187','amiry@ashdod.muni.il',null,true,62,u_og,false),
('infra','מחלקת חשמל','מנהל מחלקת חשמל','תומר כהן','08-8545185','tomerc@ashdod.muni.il',null,false,63,u_og,false),
('infra','אגף נטיעות ופיתוח','מנהל האגף ופקיד יערות עירוני','יוסי לרר','08-8545251',null,null,true,64,u_og,false),
('arch','מינהל הנדסה','מהנדס העיר','דורון חזן','08-8545303',null,null,false,71,u_dir,false),
('arch','אגף תכנון ובינוי עיר','מנהל אגף תכנון','נריה דולב','08-8545313',null,null,false,72,'https://www.ashdod.muni.il/he-il/אתר-העיר/הנדסה/תכנון-ובינוי-עיר/',false),
('fin','גזברות','גזבר העירייה וראש מינהל הכספים','עודד לוי','08-8545231','oded@ashdod.muni.il',null,false,81,u_fin,false),
('ur','מחלקת התחדשות עירונית, מינהל הנדסה','מנהלת המחלקה ובודקת רישוי תמ"א','עדן יפרח','08-8545383','edeno@ashdod.muni.il',null,false,91,u_og,false),
('moked','מרכזיית העירייה','הגדוד העברי 10, אשדוד',null,'08-8545454','contact@ashdod.muni.il',null,false,41,'https://www.ashdod.muni.il/he-il/אתר-העיר/דף-הבית/צור-קשר/צור-קשר/',false);
end $$;
