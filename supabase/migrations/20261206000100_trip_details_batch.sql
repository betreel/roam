-- Several trips' details in one request: the Profile and Trips screens asked for each trip in turn (ten trips, ten round
-- trips), which on the hosted beta's small machine adds up. Each trip is built exactly as trip_detail builds it; trips the
-- caller can't read are left out rather than failing the rest. Results keep the order of the ids asked for.
create or replace function public.trip_details(p_trip_ids uuid[])
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_me uuid := app_private.require_member();
begin
  if coalesce(cardinality(p_trip_ids), 0) > 50 then
    raise exception 'roam:validation:Ask for 50 trips or fewer.' using errcode = '22023';
  end if;
  return coalesce((
    select jsonb_agg(public.trip_detail(t.id) order by t.ord)
    from unnest(p_trip_ids) with ordinality t(id, ord)
    where app_private.can_read_trip(t.id, v_me)
  ), '[]'::jsonb);
end$$;

revoke all on function public.trip_details(uuid[]) from public, anon;
grant execute on function public.trip_details(uuid[]) to authenticated;
