-- Google's photo links expire. When the app can't load one it sends the link back; this finds what it belongs to (a
-- place, a city or state, or a country) so the edge function can look it up again and save a fresh link.
create or replace function public.google_photo_owner(p_photo_url text)
returns jsonb language sql stable security definer set search_path='' as $$
  select coalesce(
    (select jsonb_build_object('kind', 'place', 'experienceID', e.id, 'name', pl.name, 'locality', pl.locality,
                               'latitude', pl.latitude, 'longitude', pl.longitude)
     from public.places pl join public.experiences e on e.place_id = pl.id
     where pl.photo_url = p_photo_url and not pl.is_locality limit 1),
    (select jsonb_build_object('kind', 'area', 'key', a.key) from public.area_photos a where a.photo_url = p_photo_url limit 1),
    (select jsonb_build_object('kind', 'country', 'code', c.code, 'name', c.name) from public.countries c
     where c.photo_url = p_photo_url limit 1))
$$;

revoke execute on function public.google_photo_owner(text) from public, anon, authenticated;
grant execute on function public.google_photo_owner(text) to service_role;
