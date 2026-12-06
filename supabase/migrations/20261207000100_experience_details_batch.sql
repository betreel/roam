-- Several places' pages in one request, for keeping them on the phone so they open offline. Each place is built exactly
-- as experience_detail builds it; places that no longer exist are left out rather than failing the rest. Results keep
-- the order of the ids asked for.
create or replace function public.experience_details(p_experience_ids uuid[])
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform app_private.require_member();
  if coalesce(cardinality(p_experience_ids), 0) > 100 then
    raise exception 'roam:validation:Ask for 100 places or fewer.' using errcode = '22023';
  end if;
  return coalesce((
    select jsonb_agg(public.experience_detail(t.id) order by t.ord)
    from unnest(p_experience_ids) with ordinality t(id, ord)
    where exists (select 1 from public.experiences e where e.id = t.id)
  ), '[]'::jsonb);
end$$;

revoke all on function public.experience_details(uuid[]) from public, anon;
grant execute on function public.experience_details(uuid[]) to authenticated;
