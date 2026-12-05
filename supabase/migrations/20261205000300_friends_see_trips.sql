-- Trips aren't private among friends: you can see the trips a friend owns or has joined, and open them read-only.
-- Editing is still only for the owner and accepted members (can_edit_trip is unchanged).
create or replace function app_private.can_read_trip(p_trip uuid, p_viewer uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select app_private.can_edit_trip(p_trip,p_viewer)
    or exists (
      select 1 from public.trips t join public.direct_shares s on s.trip_id=t.id and s.sender_id=t.owner_id
      where t.id=p_trip and s.recipient_id=p_viewer and app_private.is_active_friend(p_viewer,t.owner_id))
    or exists (
      select 1 from public.trips t
      where t.id=p_trip and not app_private.is_blocked_pair(p_viewer,t.owner_id) and (
        app_private.is_active_friend(p_viewer,t.owner_id)
        or exists (select 1 from public.trip_members m
                   where m.trip_id=t.id and m.accepted_at is not null and app_private.is_active_friend(p_viewer,m.member_id))))
$$;

-- A friend's trips (ones they own or have joined), newest first, for Trips on their profile.
create or replace function public.member_trips(p_member uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare v_me uuid:=app_private.require_member();
begin
  if p_member <> v_me and (not app_private.are_friends(v_me,p_member) or app_private.is_blocked_pair(v_me,p_member)) then
    return '[]'::jsonb;
  end if;
  return coalesce((select jsonb_agg(app_private.trip_json(t.id,v_me) order by t.start_date desc nulls last,t.created_at desc,t.id)
    from public.trips t
    where t.owner_id=p_member
       or exists (select 1 from public.trip_members m where m.trip_id=t.id and m.member_id=p_member and m.accepted_at is not null)),
    '[]'::jsonb);
end$$;

revoke execute on function public.member_trips(uuid) from public, anon;
grant execute on function public.member_trips(uuid) to authenticated;
