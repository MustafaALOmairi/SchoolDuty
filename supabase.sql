-- ============================================================
-- نظام مناوبات الحافلات المدرسية – قاعدة بيانات Supabase (عدة مدارس)
-- انسخ هذا الملف كامل والصقه في: SQL Editor ← New query ← Run
-- تقدر تشغّله أكثر من مرة بدون مشاكل، وبياناتك ما تضيع.
-- ============================================================
-- عند الترقية من نسخة قديمة (مدرسة واحدة): بيانات المدرسة الحالية تنتقل لمدرسة رمزها 'fida'.
-- لو تبي رمزاً ثانياً غيّر الكلمة في السطر اللي فيه  v_slug text := 'fida'  (حروف إنجليزية صغيرة وأرقام و - فقط).

-- ---------- المدارس ----------
create table if not exists public.schools (
  id         text primary key check (id ~ '^[a-z0-9][a-z0-9-]{1,29}$'),  -- رمز المدرسة في الرابط ?s=
  name       text not null,
  active     boolean not null default true,
  created_at timestamptz not null default now()
);

-- روابط الدعوة لتسجيل مدير المدرسة
create table if not exists public.school_invites (
  token      text primary key,
  school_id  text not null references public.schools (id) on delete cascade,
  role       text not null default 'admin' check (role in ('admin', 'supervisor')),
  used_by    uuid,
  used_at    timestamptz,
  created_at timestamptz not null default now()
);

-- المدير العام (صاحب صفحة المدارس)
create table if not exists public.super_admins (
  user_id uuid primary key references auth.users (id) on delete cascade
);

-- ---------- جداول المدرسة ----------
create table if not exists public.profiles (
  id        uuid primary key references auth.users (id) on delete cascade,
  school_id text,
  name      text,
  email     text,
  role      text not null default 'supervisor' check (role in ('admin', 'supervisor'))
);

create table if not exists public.settings (
  school_id text,
  id        text not null,
  data      jsonb not null
);

create table if not exists public.drivers (
  id            text primary key,
  school_id     text,
  name          text not null,
  area          text,
  phone         text,
  phone2        text,
  bus_no        text,
  plate         text,
  capacity      text,
  license_exp   text,
  insurance_exp text,
  active        boolean not null default true,
  notes         text
);

create table if not exists public.duties (
  id          text primary key,
  school_id   text,
  type        text not null,
  date        text not null,
  driver_id   text,
  dest        text,
  note        text,
  done        boolean not null default false,
  reminded_at text
);
-- مناوبات التوزيع بالدور (تتعدل تلقائياً عند تغيير الجدول)
alter table public.duties add column if not exists auto boolean not null default false;
-- أنواع المناوبات: going = المناوبة الخارجية، school = في المدرسة، guard_am / guard_pm = حراسة صباحية / ليلية
alter table public.duties drop constraint if exists duties_type_check;
alter table public.duties add constraint duties_type_check check (type in ('going', 'school', 'guard_am', 'guard_pm'));
-- نوع الشخص: driver = سائق، guard = حارس، bus_sup = مشرف حافلة (مربوط برقم الحافلة)
alter table public.drivers add column if not exists kind text not null default 'driver';
alter table public.drivers drop constraint if exists drivers_kind_check;
alter table public.drivers add constraint drivers_kind_check check (kind in ('driver', 'guard', 'bus_sup'));

create table if not exists public.leaves (
  id        text primary key,
  school_id text,
  driver_id text,
  date_from text,
  date_to   text,
  reason    text
);

-- السائق البديل (ينوب مؤقتاً عن سائق)
create table if not exists public.subs (
  id        text primary key,
  school_id text,
  driver_id text,
  name      text not null,
  phone     text,
  bus_no    text,
  date_from text,
  date_to   text,
  note      text
);
-- مصدر البديل: admin = من لوحة التحكم، link = السائق نفسه من رابط واتساب
alter table public.subs add column if not exists source text;

-- رمز سري لكل مناوبة (للرابط اللي يوصل السائق في واتساب). لا يُقرأ إلا من المشرفين
create table if not exists public.duty_tokens (
  id        text primary key,   -- رقم المناوبة
  school_id text,
  token     text not null unique
);

-- الملاحظات والشكاوى من الصفحة العامة
create table if not exists public.feedback (
  id         text primary key default ('F' || substr(md5(random()::text || clock_timestamp()::text), 1, 10)),
  school_id  text not null references public.schools (id) on delete cascade,
  kind       text not null default 'note' check (kind in ('note', 'complaint', 'suggestion')),
  sender     text check (sender in ('driver', 'parent', 'staff', 'other')),
  name       text,
  phone      text,
  message    text not null,
  status     text not null default 'new' check (status in ('new', 'progress', 'closed')),
  reply      text,
  created_at timestamptz not null default now()
);
create index if not exists feedback_school_idx on public.feedback (school_id, created_at desc);

create table if not exists public.log (
  id        text primary key,
  school_id text,
  t         text,
  msg       text,
  by_name   text
);

-- الترقية من نسخة قديمة: عمود المدرسة لكل الجداول
alter table public.profiles    add column if not exists school_id text;
-- صلاحيات المشرف: قائمة أقسام، أو فاضية = كل الأقسام
alter table public.profiles    add column if not exists perms jsonb;
alter table public.settings    add column if not exists school_id text;
alter table public.drivers     add column if not exists school_id text;
alter table public.duties      add column if not exists school_id text;
alter table public.leaves      add column if not exists school_id text;
alter table public.subs        add column if not exists school_id text;
alter table public.duty_tokens add column if not exists school_id text;
alter table public.log         add column if not exists school_id text;

-- نقل بيانات المدرسة الحالية (النسخة القديمة) إلى أول مدرسة
do $$
declare
  v_slug text := 'fida';   -- ← رمز المدرسة الحالية في الرابط
  v_name text;
begin
  if exists (select 1 from public.settings where school_id is null)
     or exists (select 1 from public.profiles where school_id is null)
     or exists (select 1 from public.drivers where school_id is null)
     or exists (select 1 from public.duties where school_id is null) then
    select data->>'school' into v_name from public.settings where id = 'main' and school_id is null limit 1;
    insert into public.schools (id, name) values (v_slug, coalesce(nullif(v_name, ''), v_slug)) on conflict (id) do nothing;
    update public.profiles    set school_id = v_slug where school_id is null;
    update public.settings    set school_id = v_slug where school_id is null;
    update public.drivers     set school_id = v_slug where school_id is null;
    update public.duties      set school_id = v_slug where school_id is null;
    update public.leaves      set school_id = v_slug where school_id is null;
    update public.subs        set school_id = v_slug where school_id is null;
    update public.duty_tokens set school_id = v_slug where school_id is null;
    update public.log         set school_id = v_slug where school_id is null;
    -- مديرو المدرسة الحالية يصيرون مديرين عامين (لو ما فيه مدير عام)
    if not exists (select 1 from public.super_admins) then
      insert into public.super_admins (user_id) select id from public.profiles where role = 'admin' and school_id = v_slug on conflict do nothing;
    end if;
  end if;
end $$;

-- كل صف لازم يتبع مدرسة، ويُحذف مع حذفها
do $$
declare t text;
begin
  foreach t in array array['profiles', 'settings', 'drivers', 'duties', 'leaves', 'subs', 'duty_tokens', 'log'] loop
    execute format('alter table public.%I alter column school_id set not null', t);
    if not exists (select 1 from pg_constraint where conname = t || '_school_fk') then
      execute format('alter table public.%I add constraint %I foreign key (school_id) references public.schools (id) on delete cascade', t, t || '_school_fk');
    end if;
    execute format('create index if not exists %I on public.%I (school_id)', t || '_school_idx', t);
  end loop;
  -- الإعدادات: مفتاح لكل مدرسة (main و rotation)
  if exists (select 1 from pg_constraint where conname = 'settings_pkey' and array_length(conkey, 1) = 1) then
    alter table public.settings drop constraint settings_pkey;
  end if;
  if not exists (select 1 from pg_constraint where conname = 'settings_pkey') then
    alter table public.settings add constraint settings_pkey primary key (school_id, id);
  end if;
end $$;
create index if not exists duties_school_date_idx on public.duties (school_id, date);
create index if not exists log_school_t_idx on public.log (school_id, t desc);

-- ---------- دوال الصلاحيات ----------
create or replace function public.is_super() returns boolean
language sql security definer stable set search_path = public as $$
  select exists (select 1 from public.super_admins where user_id = auth.uid());
$$;

create or replace function public.is_staff_of(sid text) returns boolean
language sql security definer stable set search_path = public as $$
  select exists (select 1 from public.profiles p join public.schools s on s.id = p.school_id
                 where p.id = auth.uid() and p.school_id = sid and s.active);
$$;

create or replace function public.is_admin_of(sid text) returns boolean
language sql security definer stable set search_path = public as $$
  select exists (select 1 from public.profiles p join public.schools s on s.id = p.school_id
                 where p.id = auth.uid() and p.school_id = sid and p.role = 'admin' and s.active);
$$;

-- صلاحية قسم معيّن: المدير له كل شي، والمشرف حسب قائمته (بدون قائمة = كل الأقسام)
-- الأقسام: schedule, drivers, leaves, notify, reports, feedback
create or replace function public.has_perm(sid text, perm text) returns boolean
language sql security definer stable set search_path = public as $$
  select exists (select 1 from public.profiles p join public.schools s on s.id = p.school_id
                 where p.id = auth.uid() and p.school_id = sid and s.active
                   and (p.role = 'admin' or p.perms is null or jsonb_typeof(p.perms) <> 'array' or p.perms ? perm));
$$;

-- ---------- تفعيل الحماية ----------
alter table public.schools        enable row level security;
alter table public.school_invites enable row level security;
alter table public.super_admins   enable row level security;
alter table public.profiles       enable row level security;
alter table public.settings       enable row level security;
alter table public.drivers        enable row level security;
alter table public.duties         enable row level security;
alter table public.leaves         enable row level security;
alter table public.subs           enable row level security;
alter table public.duty_tokens    enable row level security;
alter table public.log            enable row level security;
alter table public.feedback       enable row level security;

-- حذف السياسات القديمة
do $$
declare r record;
begin
  for r in select policyname, tablename from pg_policies where schemaname = 'public'
    and tablename in ('schools', 'school_invites', 'super_admins', 'profiles', 'settings', 'drivers', 'duties', 'leaves', 'subs', 'duty_tokens', 'log', 'feedback') loop
    execute format('drop policy %I on public.%I', r.policyname, r.tablename);
  end loop;
end $$;
drop function if exists public.can_bootstrap();
drop function if exists public.is_staff();
drop function if exists public.is_admin();

-- المدارس: أسماؤها عامة، والمدير العام فقط يعدّلها
create policy schools_read  on public.schools for select using (true);
create policy schools_write on public.schools for all using (public.is_super()) with check (public.is_super());
create policy invites_all   on public.school_invites for all using (public.is_super()) with check (public.is_super());
create policy super_read    on public.super_admins for select using (user_id = auth.uid());

-- المستخدمون: كل مدير يشوف ويدير مستخدمي مدرسته
create policy profiles_read   on public.profiles for select using (id = auth.uid() or public.is_admin_of(school_id) or public.is_super());
create policy profiles_insert on public.profiles for insert with check (public.is_admin_of(school_id));
create policy profiles_update on public.profiles for update using (public.is_admin_of(school_id)) with check (public.is_admin_of(school_id));
create policy profiles_delete on public.profiles for delete using (public.is_admin_of(school_id) and id <> auth.uid());

-- الإعدادات: يقرأها الجميع، ويعدّلها مدير المدرسة. قائمة الدور يعدّلها المشرفون
create policy settings_read     on public.settings for select using (true);
create policy settings_write    on public.settings for all using (public.is_admin_of(school_id)) with check (public.is_admin_of(school_id));
create policy settings_rotation on public.settings for all using (id = 'rotation' and public.has_perm(school_id, 'schedule')) with check (id = 'rotation' and public.has_perm(school_id, 'schedule'));

-- المناوبات: يقرأها الجميع، ويعدّلها مشرفو المدرسة
create policy duties_read  on public.duties for select using (true);
create policy duties_write on public.duties for all using (public.is_staff_of(school_id)) with check (public.is_staff_of(school_id));

-- بيانات فيها أرقام هواتف: يقرأها مشرفو المدرسة، ويعدّلها صاحب صلاحية القسم
create policy drivers_read on public.drivers for select using (public.is_staff_of(school_id));
create policy drivers_ins  on public.drivers for insert with check (public.has_perm(school_id, 'drivers'));
create policy drivers_upd  on public.drivers for update using (public.has_perm(school_id, 'drivers')) with check (public.has_perm(school_id, 'drivers'));
create policy drivers_del  on public.drivers for delete using (public.has_perm(school_id, 'drivers'));
create policy leaves_read  on public.leaves  for select using (public.is_staff_of(school_id));
create policy leaves_ins   on public.leaves  for insert with check (public.has_perm(school_id, 'leaves') or public.has_perm(school_id, 'drivers'));
create policy leaves_upd   on public.leaves  for update using (public.has_perm(school_id, 'leaves') or public.has_perm(school_id, 'drivers')) with check (public.has_perm(school_id, 'leaves') or public.has_perm(school_id, 'drivers'));
create policy leaves_del   on public.leaves  for delete using (public.has_perm(school_id, 'leaves') or public.has_perm(school_id, 'drivers'));
create policy subs_read    on public.subs    for select using (public.is_staff_of(school_id));
create policy subs_ins     on public.subs    for insert with check (public.has_perm(school_id, 'leaves') or public.has_perm(school_id, 'drivers'));
create policy subs_upd     on public.subs    for update using (public.has_perm(school_id, 'leaves') or public.has_perm(school_id, 'drivers')) with check (public.has_perm(school_id, 'leaves') or public.has_perm(school_id, 'drivers'));
create policy subs_del     on public.subs    for delete using (public.has_perm(school_id, 'leaves') or public.has_perm(school_id, 'drivers'));

-- الملاحظات والشكاوى: يرسلها الزوار عبر دالة، ويطّلع عليها صاحب صلاحية القسم
create policy feedback_all on public.feedback for all using (public.has_perm(school_id, 'feedback')) with check (public.has_perm(school_id, 'feedback'));
create policy duty_tokens_all on public.duty_tokens for all using (public.is_staff_of(school_id)) with check (public.is_staff_of(school_id));

-- سجل العمليات
create policy log_read   on public.log for select using (public.is_staff_of(school_id));
create policy log_insert on public.log for insert with check (public.is_staff_of(school_id));
create policy log_delete on public.log for delete using (public.is_admin_of(school_id));

-- ---------- عروض عامة بدون أرقام الهواتف ----------
drop view if exists public.public_drivers;
create view public.public_drivers as
  select id, name, area, bus_no, active, school_id, kind from public.drivers;
grant select on public.public_drivers to anon, authenticated;

drop view if exists public.public_subs;
create view public.public_subs as
  select id, driver_id, name, bus_no, date_from, date_to, school_id from public.subs;
grant select on public.public_subs to anon, authenticated;

-- الإجازات للعامة (بدون السبب) حتى تظهر حالة كل شخص: متاح أو غير متاح
drop view if exists public.public_leaves;
create view public.public_leaves as
  select id, driver_id, date_from, date_to, school_id from public.leaves;
grant select on public.public_leaves to anon, authenticated;

-- ---------- أدوات مساعدة ----------
create or replace function public.new_id() returns text
language sql volatile as $$ select substr(md5(random()::text || clock_timestamp()::text), 1, 10) $$;

create or replace function public.new_token() returns text
language sql volatile set search_path = public, extensions as $$
  select translate(encode(extensions.gen_random_bytes(12), 'base64'), '+/=', 'xyz')
$$;

-- غيّر المنطقة الزمنية هنا لو المدارس خارج عُمان
create or replace function public.badil_today() returns text
language sql stable as $$ select to_char((now() at time zone 'Asia/Muscat')::date, 'YYYY-MM-DD') $$;

create or replace function public.add_log(sid text, msg text, by_name text) returns void
language sql security definer set search_path = public as $$
  insert into public.log (id, school_id, t, msg, by_name)
  values ('L' || public.new_id(), sid, to_char(now() at time zone 'utc', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'), msg, by_name);
$$;
revoke all on function public.add_log(text, text, text) from public, anon, authenticated;

-- ---------- الإعداد لأول مرة (قاعدة بيانات فاضية) ----------
-- أول مستخدم يسوي أول مدرسة ويصير مديرها والمدير العام
create or replace function public.bootstrap(p_slug text, p_settings jsonb, p_name text) returns json
language plpgsql security definer set search_path = public as $$
declare v_email text;
begin
  if auth.uid() is null then return json_build_object('ok', false, 'error', 'auth'); end if;
  if exists (select 1 from public.schools) then return json_build_object('ok', false, 'error', 'exists'); end if;
  if p_slug !~ '^[a-z0-9][a-z0-9-]{1,29}$' then return json_build_object('ok', false, 'error', 'slug'); end if;
  select email into v_email from auth.users where id = auth.uid();
  insert into public.schools (id, name) values (p_slug, coalesce(nullif(p_settings->>'school', ''), p_slug));
  insert into public.settings (school_id, id, data) values (p_slug, 'main', p_settings);
  insert into public.profiles (id, school_id, name, email, role) values (auth.uid(), p_slug, p_name, v_email, 'admin')
    on conflict (id) do update set school_id = excluded.school_id, name = excluded.name, role = 'admin';
  insert into public.super_admins (user_id) values (auth.uid()) on conflict do nothing;
  perform public.add_log(p_slug, 'إعداد النظام لـ ' || coalesce(p_settings->>'school', p_slug), p_name);
  return json_build_object('ok', true, 'school', p_slug);
end $$;

create or replace function public.can_bootstrap() returns boolean
language sql security definer stable set search_path = public as $$ select not exists (select 1 from public.schools) $$;

-- ---------- صفحة المدارس (للمدير العام فقط) ----------
create or replace function public.create_school(p_slug text, p_settings jsonb) returns json
language plpgsql security definer set search_path = public as $$
declare v_token text;
begin
  if not public.is_super() then return json_build_object('ok', false, 'error', 'denied'); end if;
  if p_slug !~ '^[a-z0-9][a-z0-9-]{1,29}$' then return json_build_object('ok', false, 'error', 'slug'); end if;
  if exists (select 1 from public.schools where id = p_slug) then return json_build_object('ok', false, 'error', 'taken'); end if;
  if coalesce(btrim(p_settings->>'school'), '') = '' then return json_build_object('ok', false, 'error', 'name'); end if;
  insert into public.schools (id, name) values (p_slug, btrim(p_settings->>'school'));
  insert into public.settings (school_id, id, data) values (p_slug, 'main', p_settings);
  v_token := public.new_token();
  insert into public.school_invites (token, school_id) values (v_token, p_slug);
  return json_build_object('ok', true, 'school', p_slug, 'invite', v_token);
end $$;

-- رابط دعوة جديد (يلغي الروابط القديمة غير المستخدمة)
create or replace function public.new_invite(p_slug text) returns json
language plpgsql security definer set search_path = public as $$
declare v_token text;
begin
  if not public.is_super() then return json_build_object('ok', false, 'error', 'denied'); end if;
  if not exists (select 1 from public.schools where id = p_slug) then return json_build_object('ok', false, 'error', 'missing'); end if;
  delete from public.school_invites where school_id = p_slug and used_by is null;
  v_token := public.new_token();
  insert into public.school_invites (token, school_id) values (v_token, p_slug);
  return json_build_object('ok', true, 'invite', v_token);
end $$;

create or replace function public.schools_overview() returns json
language plpgsql security definer stable set search_path = public as $$
begin
  if not public.is_super() then return json_build_object('ok', false, 'error', 'denied'); end if;
  return json_build_object('ok', true, 'schools', (select coalesce(json_agg(x order by x.created_at), '[]'::json) from (
    select s.id, s.name, s.active, s.created_at,
      (select st.data->>'logo' from public.settings st where st.school_id = s.id and st.id = 'main') as logo,
      (select count(*) from public.drivers d where d.school_id = s.id and d.active) as drivers,
      (select count(*) from public.profiles p where p.school_id = s.id) as users,
      (select coalesce(json_agg(json_build_object('name', p.name, 'email', p.email)), '[]'::json) from public.profiles p where p.school_id = s.id and p.role = 'admin') as admins,
      (select max(l.t) from public.log l where l.school_id = s.id) as last_activity,
      (select i.token from public.school_invites i where i.school_id = s.id and i.used_by is null order by i.created_at desc limit 1) as invite
    from public.schools s) x));
end $$;

create or replace function public.set_school_active(p_slug text, p_active boolean) returns json
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_super() then return json_build_object('ok', false, 'error', 'denied'); end if;
  update public.schools set active = p_active where id = p_slug;
  return json_build_object('ok', found);
end $$;

-- حذف مدرسة وكل بياناتها نهائياً
create or replace function public.delete_school(p_slug text) returns json
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_super() then return json_build_object('ok', false, 'error', 'denied'); end if;
  delete from public.schools where id = p_slug;
  return json_build_object('ok', found);
end $$;

-- ---------- رابط الدعوة (مدير المدرسة يسجّل حسابه) ----------
create or replace function public.invite_info(p_token text) returns json
language plpgsql security definer stable set search_path = public as $$
declare i public.school_invites; s public.schools; st jsonb;
begin
  select * into i from public.school_invites where token = p_token;
  if not found then return json_build_object('ok', false, 'error', 'invalid'); end if;
  if i.used_by is not null then return json_build_object('ok', false, 'error', 'used', 'school', i.school_id); end if;
  select * into s from public.schools where id = i.school_id;
  select data into st from public.settings where school_id = i.school_id and id = 'main';
  return json_build_object('ok', true, 'school', s.id, 'name', s.name, 'logo', st->>'logo', 'role', i.role);
end $$;

create or replace function public.accept_invite(p_token text, p_name text) returns json
language plpgsql security definer set search_path = public as $$
declare i public.school_invites; p public.profiles; v_email text;
begin
  if auth.uid() is null then return json_build_object('ok', false, 'error', 'auth'); end if;
  select * into i from public.school_invites where token = p_token for update;
  if not found then return json_build_object('ok', false, 'error', 'invalid'); end if;
  if i.used_by is not null then return json_build_object('ok', false, 'error', 'used', 'school', i.school_id); end if;
  select * into p from public.profiles where id = auth.uid();
  if found then return json_build_object('ok', false, 'error', 'has_school', 'school', p.school_id); end if;
  select email into v_email from auth.users where id = auth.uid();
  insert into public.profiles (id, school_id, name, email, role) values (auth.uid(), i.school_id, nullif(btrim(p_name), ''), v_email, i.role);
  update public.school_invites set used_by = auth.uid(), used_at = now() where token = p_token;
  perform public.add_log(i.school_id, 'تفعيل حساب ' || coalesce(nullif(btrim(p_name), ''), v_email) || ' من رابط الدعوة', coalesce(nullif(btrim(p_name), ''), v_email));
  return json_build_object('ok', true, 'school', i.school_id);
end $$;

-- ---------- البديل من رابط واتساب (بدون تسجيل دخول) ----------
-- معلومات المناوبة للرابط: بدون أرقام هواتف
create or replace function public.badil_info(p_token text) returns json
language plpgsql security definer stable set search_path = public as $$
declare d public.duties; drv public.drivers; s public.subs; st jsonb;
begin
  select du.* into d from public.duty_tokens t join public.duties du on du.id = t.id where t.token = p_token;
  if not found then return json_build_object('ok', false, 'error', 'invalid'); end if;
  select * into drv from public.drivers where id = d.driver_id;
  select * into s from public.subs where driver_id = d.driver_id and date_from <= d.date and date_to >= d.date order by date_from desc limit 1;
  select data into st from public.settings where school_id = d.school_id and id = 'main';
  return json_build_object(
    'ok', true,
    'expired', d.date < public.badil_today(),
    'date', d.date,
    'duties', (select coalesce(json_agg(json_build_object('type', x.type, 'dest', x.dest) order by x.type), '[]'::json)
               from public.duties x where x.driver_id = d.driver_id and x.date = d.date),
    'driver', json_build_object('name', drv.name, 'bus', drv.bus_no),
    'sub', case when s.id is null then null else json_build_object('name', s.name, 'source', s.source) end,
    'school', st->>'school', 'logo', st->>'logo', 'weekend', st->'weekend',
    'drivers', (select coalesce(json_agg(json_build_object('id', r.id, 'name', r.name, 'bus', r.bus_no,
                  'busy', exists (select 1 from public.duties y where y.driver_id = r.id and y.date = d.date)) order by r.name), '[]'::json)
                from public.drivers r where r.school_id = d.school_id and r.kind = drv.kind and r.active and r.id <> d.driver_id));
end $$;

-- السائق يحط بديله: زميل من القائمة (p_driver) أو شخص جديد (p_name و p_phone)
create or replace function public.badil_set(p_token text, p_driver text, p_name text, p_phone text, p_note text)
returns json language plpgsql security definer set search_path = public as $$
declare d public.duties; drv public.drivers; col public.drivers; s public.subs; nm text; ph text; bus text;
begin
  select du.* into d from public.duty_tokens t join public.duties du on du.id = t.id where t.token = p_token;
  if not found then return json_build_object('ok', false, 'error', 'invalid'); end if;
  if d.date < public.badil_today() then return json_build_object('ok', false, 'error', 'expired'); end if;
  select * into drv from public.drivers where id = d.driver_id;
  if coalesce(p_driver, '') <> '' then
    select * into col from public.drivers where id = p_driver and school_id = d.school_id and kind = drv.kind and active and id <> d.driver_id;
    if not found then return json_build_object('ok', false, 'error', 'driver'); end if;
    nm := col.name; ph := col.phone; bus := col.bus_no;
  else
    nm := left(btrim(coalesce(p_name, '')), 80);
    ph := left(regexp_replace(coalesce(p_phone, ''), '[^0-9+ ]', '', 'g'), 20);
    if length(nm) < 2 then return json_build_object('ok', false, 'error', 'name'); end if;
    if length(regexp_replace(ph, '[^0-9]', '', 'g')) < 8 then return json_build_object('ok', false, 'error', 'phone'); end if;
  end if;
  select * into s from public.subs where driver_id = d.driver_id and date_from <= d.date and date_to >= d.date order by date_from desc limit 1;
  if s.id is not null and coalesce(s.source, '') <> 'link' then return json_build_object('ok', false, 'error', 'has_sub', 'name', s.name); end if;
  if s.id is not null then delete from public.subs where id = s.id; end if;
  insert into public.subs (id, school_id, driver_id, name, phone, bus_no, date_from, date_to, note, source)
    values ('L' || public.new_id(), d.school_id, d.driver_id, nm, nullif(ph, ''), bus, d.date, d.date,
            nullif(left(btrim(coalesce(p_note, '')), 200), ''), 'link');
  perform public.add_log(d.school_id, 'السائق ' || drv.name || ' وضع بديلاً عنه يوم ' || d.date || ': ' || nm || case when col.id is not null then ' (زميل)' else '' end, drv.name);
  return json_build_object('ok', true, 'name', nm);
end $$;

-- السائق يلغي البديل اللي حطه بنفسه
create or replace function public.badil_cancel(p_token text) returns json
language plpgsql security definer set search_path = public as $$
declare d public.duties; drv public.drivers; s public.subs;
begin
  select du.* into d from public.duty_tokens t join public.duties du on du.id = t.id where t.token = p_token;
  if not found then return json_build_object('ok', false, 'error', 'invalid'); end if;
  if d.date < public.badil_today() then return json_build_object('ok', false, 'error', 'expired'); end if;
  select * into s from public.subs where driver_id = d.driver_id and date_from <= d.date and date_to >= d.date and source = 'link' limit 1;
  if s.id is null then return json_build_object('ok', false, 'error', 'none'); end if;
  delete from public.subs where id = s.id;
  select * into drv from public.drivers where id = d.driver_id;
  perform public.add_log(d.school_id, 'السائق ' || drv.name || ' ألغى البديل (' || s.name || ') يوم ' || d.date, drv.name);
  return json_build_object('ok', true);
end $$;

-- ---------- إرسال ملاحظة أو شكوى من الصفحة العامة (بدون تسجيل دخول) ----------
create or replace function public.feedback_submit(p_school text, p_kind text, p_sender text, p_name text, p_phone text, p_message text) returns json
language plpgsql security definer set search_path = public as $$
declare v_msg text := left(btrim(coalesce(p_message, '')), 2000);
begin
  if not exists (select 1 from public.schools where id = p_school and active) then return json_build_object('ok', false, 'error', 'school'); end if;
  if length(v_msg) < 3 then return json_build_object('ok', false, 'error', 'message'); end if;
  if coalesce(p_kind, '') not in ('note', 'complaint', 'suggestion') then return json_build_object('ok', false, 'error', 'kind'); end if;
  -- حماية من الإزعاج: 60 رسالة في الساعة لكل مدرسة كحد أقصى
  if (select count(*) from public.feedback where school_id = p_school and created_at > now() - interval '1 hour') >= 60 then
    return json_build_object('ok', false, 'error', 'busy');
  end if;
  insert into public.feedback (school_id, kind, sender, name, phone, message)
    values (p_school, p_kind, case when p_sender in ('driver', 'parent', 'staff', 'other') then p_sender else 'other' end,
            nullif(left(btrim(coalesce(p_name, '')), 80), ''), nullif(left(regexp_replace(coalesce(p_phone, ''), '[^0-9+ ]', '', 'g'), 20), ''), v_msg);
  return json_build_object('ok', true);
end $$;

-- ---------- صلاحيات تشغيل الدوال ----------
do $$
declare f text;
begin
  foreach f in array array['bootstrap(text, jsonb, text)', 'create_school(text, jsonb)', 'new_invite(text)', 'schools_overview()',
    'set_school_active(text, boolean)', 'delete_school(text)', 'accept_invite(text, text)'] loop
    execute 'revoke all on function public.' || f || ' from public, anon';
    execute 'grant execute on function public.' || f || ' to authenticated';
  end loop;
  foreach f in array array['feedback_submit(text, text, text, text, text, text)', 'invite_info(text)', 'can_bootstrap()', 'badil_info(text)', 'badil_set(text, text, text, text, text)', 'badil_cancel(text)'] loop
    execute 'revoke all on function public.' || f || ' from public';
    execute 'grant execute on function public.' || f || ' to anon, authenticated';
  end loop;
end $$;

-- ---------- التحديث اللحظي ----------
do $$
declare t text;
begin
  foreach t in array array['settings', 'drivers', 'duties', 'leaves', 'subs', 'log', 'profiles', 'feedback'] loop
    if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = t) then
      execute format('alter publication supabase_realtime add table public.%I', t);
    end if;
  end loop;
end $$;
