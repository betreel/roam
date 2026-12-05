-- Everything you and one friend have sent each other (places, cities, lists, trips), newest first, for "Shared between
-- you" on their profile. The same shape as shared_with_me, with whoever sent each one as its sender.
create or replace function public.shared_between(p_other uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_me uuid := app_private.require_member();
begin
  if not app_private.are_friends(v_me, p_other) or app_private.is_blocked_pair(v_me, p_other) then
    return '[]'::jsonb;
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'sender', app_private.member_json(s.sender_id), 'message', s.message,
      'createdAt', s.created_at,
      'experience', case when s.experience_id is not null then app_private.experience_summary_json(s.experience_id, v_me) end,
      'list', case when s.list_id is not null then app_private.list_json(s.list_id, v_me) end,
      'trip', case when s.trip_id is not null then app_private.trip_json(s.trip_id, v_me) end,
      'city', s.city) order by s.created_at desc, s.id)
    from public.direct_shares s
    where (s.sender_id = v_me and s.recipient_id = p_other) or (s.sender_id = p_other and s.recipient_id = v_me)), '[]'::jsonb);
end $$;

revoke execute on function public.shared_between(uuid) from public, anon;
grant execute on function public.shared_between(uuid) to authenticated;
