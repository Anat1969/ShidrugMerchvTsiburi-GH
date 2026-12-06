-- ביקורת שטח לפי ההנחיות המלאות: הפקח בודק את הסעיפים שחלים על האתר (גודל, שלב, אחריות היזם).
-- כל ממצא נפתח עם שעון תיקון ונשלח במייל m11, וכל סימון נכנס גם לצ'קליסט של האתר.
create or replace function public.ac_inspect_guide(p_key text, p_permit text, p_inspector text, p_items jsonb, p_note text default null)
returns jsonb language plpgsql security definer set search_path=public as $$
declare r record; it record; ok int:=0; tot int:=0; sc int; nf int:=0; lst text:=''; cond text; nt text; isok boolean;
        due timestamptz := now() + make_interval(hours => ac_p('fix')::int);
begin
  perform ac_check(p_key);
  if not exists(select 1 from ac_sites where permit_no=p_permit) then raise exception 'האתר לא נמצא'; end if;
  for r in select key, value from jsonb_each(coalesce(p_items,'{}')) loop
    select i.id, i.txt, c.sort as csort,
           (select count(*) from ac_guide_items x where x.ch=i.ch and (x.sort,x.id)<=(i.sort,i.id)) as ix
      into it from ac_guide_items i join ac_guide_chapters c on c.k=i.ch where i.id=r.key::bigint;
    if it.id is null then continue; end if;
    isok := coalesce((r.value->>'ok')::boolean,false);
    nt := nullif(trim(r.value->>'note'),'');
    tot := tot+1;
    insert into ac_guide_checks(label,item_id,ok,note,by_whom,updated_at)
    values(p_permit,it.id,isok,nt,'ביקורת: '||coalesce(nullif(trim(p_inspector),''),'פקח'),now())
    on conflict(label,item_id) do update set ok=excluded.ok,note=excluded.note,by_whom=excluded.by_whom,updated_at=now();
    if isok then ok := ok+1;
    else
      cond := it.csort||'.'||it.ix||' '||left(it.txt,180);
      insert into ac_findings(permit_no,source,condition,note,due_at) values(p_permit,'inspection',cond,nt,due);
      lst := lst||'- '||cond||coalesce(': '||nt,'')||E'\n'; nf := nf+1;
    end if;
  end loop;
  if tot=0 then raise exception 'לא סומן אף סעיף'; end if;
  sc := round(ok*100.0/tot);
  insert into ac_inspections(permit_no,inspector,c,score,note) values(p_permit,p_inspector,jsonb_build_object('mode','guide','items',p_items),sc,p_note);
  update ac_sites set score=sc where permit_no=p_permit;
  perform ac_log(p_permit,'e6','ביקורת שטח לפי ההנחיות',jsonb_build_object('score',sc,'inspector',p_inspector,'checked',tot,'findings',nf));
  if nf>0 then
    perform ac_log(p_permit,'e7','ממצאים בביקורת',jsonb_build_object('count',nf));
    perform ac_emit(p_permit,'m11',null,jsonb_build_object(
      'ממצאים_עם_תמונות',rtrim(lst,E'\n'),'תאריך_ביקורת',to_char(now() at time zone 'Asia/Jerusalem','DD.MM.YYYY'),
      'מועד_תיקון',to_char(due at time zone 'Asia/Jerusalem','DD.MM.YYYY HH24:MI')));
  end if;
  return jsonb_build_object('ok',true,'score',sc,'checked',tot,'findings',nf);
end $$;
