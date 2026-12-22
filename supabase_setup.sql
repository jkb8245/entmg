-- =====================================================================
-- 이앤티명지(주) 홈페이지(entmg.co.kr) 회원가입 · 승인 시스템 초기 설정
-- 사용 방법: Supabase Dashboard > SQL Editor 에 아래 전체를 붙여넣고 한 번 실행하세요.
-- 여러 번 실행해도 안전하게 작성했습니다.
-- (공개용 publishable 키로 동작하며, 비밀 키는 쓰지 않습니다.)
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. 회원 프로필 테이블
-- ---------------------------------------------------------------------
create table if not exists public.profiles (
  id            uuid primary key references auth.users(id) on delete cascade,
  email         text,
  name          text,
  phone         text,
  company_name  text,
  provider      text,
  role          text not null default 'member' check (role in ('member', 'admin')),
  approved      boolean not null default false,
  created_at    timestamptz not null default now()
);

comment on table public.profiles is 'entmg.co.kr 회원 프로필 (거래처 회원 승인 · 관리)';

create index if not exists profiles_email_idx on public.profiles (email);

-- ---------------------------------------------------------------------
-- 2. 가입 시 프로필 자동 생성 트리거 (handle_new_user)
--    - auth.users 에 새 행이 생기면 public.profiles 행을 자동 생성
--    - email, raw_user_meta_data 의 name / full_name / nickname, provider 저장
-- ---------------------------------------------------------------------
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  insert into public.profiles (id, email, name, phone, company_name, provider, role, approved)
  values (
    new.id,
    new.email,
    coalesce(
      nullif(new.raw_user_meta_data ->> 'name', ''),
      nullif(new.raw_user_meta_data ->> 'full_name', ''),
      nullif(new.raw_user_meta_data ->> 'nickname', ''),
      nullif(split_part(coalesce(new.email, ''), '@', 1), ''),
      '회원'
    ),
    nullif(new.raw_user_meta_data ->> 'phone', ''),
    nullif(new.raw_user_meta_data ->> 'company_name', ''),
    coalesce(
      nullif(new.raw_app_meta_data ->> 'provider', ''),
      nullif(new.raw_user_meta_data ->> 'provider', ''),
      'email'
    ),
    'member',
    false
  )
  on conflict (id) do nothing;
  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- ---------------------------------------------------------------------
-- 3. 관리자 판별 함수: public.is_admin()
--    - RLS 정책에서 호출되므로 security definer 로 두어 재귀를 막습니다.
-- ---------------------------------------------------------------------
create or replace function public.is_admin()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
      from public.profiles
     where id = auth.uid()
       and role = 'admin'
  );
$$;

revoke all on function public.is_admin() from public;
grant execute on function public.is_admin() to authenticated;

-- ---------------------------------------------------------------------
-- 4. role · approved 변경 방지 트리거 (권한 상승 차단)
--    - 일반 회원은 본인 행의 name / phone / company_name 등만 바꿀 수 있고,
--      role · approved · id 는 관리자만 변경할 수 있습니다.
--    - SQL Editor(service_role, auth.uid() is null) 에서는 그대로 통과합니다.
-- ---------------------------------------------------------------------
create or replace function public.guard_profile_privileges()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if auth.uid() is null then
    return new;  -- SQL Editor / service_role
  end if;

  if not public.is_admin() then
    if new.id is distinct from old.id then
      raise exception '회원 ID는 변경할 수 없습니다.' using errcode = '42501';
    end if;
    if new.role is distinct from old.role or new.approved is distinct from old.approved then
      raise exception '승인 상태와 권한(role, approved)은 관리자만 변경할 수 있습니다.' using errcode = '42501';
    end if;
  end if;

  return new;
end;
$$;

drop trigger if exists on_profile_guard_privileges on public.profiles;
create trigger on_profile_guard_privileges
  before update on public.profiles
  for each row execute function public.guard_profile_privileges();

-- ---------------------------------------------------------------------
-- 5. RLS(Row Level Security) 활성화 + 정책
-- ---------------------------------------------------------------------
alter table public.profiles enable row level security;

drop policy if exists "profiles_select_own"   on public.profiles;
drop policy if exists "profiles_select_admin" on public.profiles;
drop policy if exists "profiles_update_own"   on public.profiles;
drop policy if exists "profiles_update_admin" on public.profiles;

-- 본인 행 조회
create policy "profiles_select_own"
  on public.profiles for select
  to authenticated
  using (id = auth.uid());

-- 관리자만 전체 회원 목록 조회
create policy "profiles_select_admin"
  on public.profiles for select
  to authenticated
  using (public.is_admin());

-- 본인 행 수정 (role · approved 는 트리거가 차단)
create policy "profiles_update_own"
  on public.profiles for update
  to authenticated
  using (id = auth.uid())
  with check (id = auth.uid());

-- 관리자만 모든 회원 행 수정 (승인 / 승인 취소)
create policy "profiles_update_admin"
  on public.profiles for update
  to authenticated
  using (public.is_admin())
  with check (public.is_admin());

-- ---------------------------------------------------------------------
-- 6. 테이블 권한 정리
--    - anon: 접근 불가 / authenticated: 조회 + 수정만 / 쓰기(insert)·삭제 불가
-- ---------------------------------------------------------------------
revoke all on table public.profiles from anon, authenticated;
grant select, update on table public.profiles to authenticated;
grant all on table public.profiles to service_role;

-- ---------------------------------------------------------------------
-- 7. 기존 가입자 중 프로필이 없는 계정 백필 (신규 프로젝트면 0건)
-- ---------------------------------------------------------------------
insert into public.profiles (id, email, name, phone, company_name, provider, role, approved)
select
  u.id,
  u.email,
  coalesce(
    nullif(u.raw_user_meta_data ->> 'name', ''),
    nullif(u.raw_user_meta_data ->> 'full_name', ''),
    nullif(u.raw_user_meta_data ->> 'nickname', ''),
    nullif(split_part(coalesce(u.email, ''), '@', 1), ''),
    '회원'
  ),
  nullif(u.raw_user_meta_data ->> 'phone', ''),
  nullif(u.raw_user_meta_data ->> 'company_name', ''),
  coalesce(
    nullif(u.raw_app_meta_data ->> 'provider', ''),
    nullif(u.raw_user_meta_data ->> 'provider', ''),
    'email'
  ),
  'member',
  false
from auth.users u
on conflict (id) do nothing;

-- ---------------------------------------------------------------------
-- 8. API 스키마 캐시 갱신
-- ---------------------------------------------------------------------
notify pgrst, 'reload schema';

-- =====================================================================
-- [첫 관리자(이사님) 지정]  ★ 최초 1회만 실행하세요. ★
-- 아래 주석을 지우고 '여기에_이사님_이메일' 부분을 실제 이메일로 바꿔 실행하면
-- 해당 계정이 관리자(role = 'admin') + 승인 상태(approved = true)가 됩니다.
--
-- update public.profiles
--    set role = 'admin', approved = true
--  where email = '여기에_이사님_이메일';
--
-- 지정 후에는 홈페이지 상단에 나타나는 [회원관리] 버튼으로
-- 가입 회원 목록 조회 및 승인 / 승인 취소를 할 수 있습니다.
-- =====================================================================
