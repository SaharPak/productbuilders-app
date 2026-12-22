-- Protect profiles.is_admin and products.status from ordinary users.
--
-- The RLS policies from 001 decide which rows a user may write, not which
-- columns. A signed-in user could therefore set is_admin = true on their own
-- profile, and a builder could undo a moderation decision on their own product.
--
-- Both triggers are SECURITY INVOKER on purpose, so row_security_active() is
-- evaluated for the role that runs the statement:
--   * anon / authenticated (API requests) are subject to RLS -> rules apply
--   * service_role, the SQL editor and the table owner are not -> unrestricted
--
-- This migration does not depend on 004-006 and can run before or after them.

-- 1. profiles.is_admin can only be changed by a trusted role.
create or replace function public.protect_profile_admin_flag()
returns trigger as $$
begin
  if not row_security_active(tg_relid) then
    return new;
  end if;

  if tg_op = 'INSERT' then
    if coalesce(new.is_admin, false) then
      raise exception 'Not allowed to set is_admin'
        using errcode = 'insufficient_privilege';
    end if;
  elsif new.is_admin is distinct from old.is_admin then
    raise exception 'Not allowed to change is_admin'
      using errcode = 'insufficient_privilege';
  end if;

  return new;
end;
$$ language plpgsql security invoker set search_path = '';

drop trigger if exists protect_profile_admin_flag on public.profiles;
create trigger protect_profile_admin_flag
  before insert or update on public.profiles
  for each row execute function public.protect_profile_admin_flag();

-- 2. products.status can only be changed by an admin or a trusted role.
--    Builders may still withdraw their own product (status = 'removed').
create or replace function public.protect_product_moderation()
returns trigger as $$
begin
  if new.status is not distinct from old.status
     or new.status = 'removed'
     or not row_security_active(tg_relid)
     or exists (
       select 1 from public.profiles
       where id = auth.uid() and is_admin = true
     )
  then
    return new;
  end if;

  raise exception 'Only admins can change the product status'
    using errcode = 'insufficient_privilege';
end;
$$ language plpgsql security invoker set search_path = '';

drop trigger if exists protect_product_moderation on public.products;
create trigger protect_product_moderation
  before update on public.products
  for each row execute function public.protect_product_moderation();
