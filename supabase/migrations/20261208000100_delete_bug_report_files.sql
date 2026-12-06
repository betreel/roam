-- Deleting an account now also removes the member's bug report screenshots and recordings (their folder in the
-- bug-reports bucket). Their bug_reports rows already went with the auth user; the files were left behind. The job now
-- queues those files for the Storage cleanup worker and stays open until they're gone, like photos and avatars.
-- Copies the bug-report-issue function made under issues/ for public GitHub links aren't in the member's folder, so
-- they stay, as the privacy policy says.

create or replace function public.process_account_deletion(p_job uuid,p_worker uuid,p_apple_revocation text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_job app_private.account_deletion_jobs; v_object record;
begin
  select * into v_job from app_private.account_deletion_jobs where id=p_job and claimed_by=p_worker and lease_expires_at>now() for update;
  if not found then raise exception 'roam:forbidden:not_leased' using errcode='42501'; end if;
  if p_apple_revocation is null or p_apple_revocation not in('not_applicable','completed','not_configured','failed')
     or (v_job.apple_revocation='not_applicable' and p_apple_revocation<>'not_applicable') then
    perform app_private.validation_error('Invalid revocation state.');
  end if;
  if v_job.relational_deleted_at is null then
    update public.places set provenance=provenance-'resolvedBy' where provenance->>'resolvedBy'=v_job.user_id::text;
    delete from public.profiles where id=v_job.user_id;
    delete from auth.users where id=v_job.user_id;
    update app_private.account_deletion_jobs set relational_deleted_at=now() where id=p_job returning * into v_job;
  end if;
  for v_object in select o.bucket_id,o.name from storage.objects o
      where o.bucket_id in('avatars','visit-media','bug-reports') and (storage.foldername(o.name))[1]=v_job.user_id::text loop
    if not exists(select 1 from app_private.storage_cleanup j where j.bucket=v_object.bucket_id and j.object_path=v_object.name and j.done_at is null) then
      perform app_private.enqueue_storage_cleanup(v_object.bucket_id,v_object.name,'account_deleted');
    end if;
  end loop;
  update app_private.account_deletion_jobs
    set apple_revocation=case when v_job.apple_revocation in ('completed','failed') then v_job.apple_revocation else p_apple_revocation end,
        last_error=null,claimed_by=null,lease_expires_at=null,
        next_attempt_at=now()+interval'30 seconds',updated_at=now()
    where id=p_job returning * into v_job;
  return public.refresh_account_deletion(p_job);
end$$;

create or replace function public.refresh_account_deletion(p_job uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_job app_private.account_deletion_jobs; v_pending boolean;
begin
  select * into v_job from app_private.account_deletion_jobs where id=p_job for update;
  if not found then raise exception 'roam:not_found' using errcode='P0002'; end if;
  if v_job.relational_deleted_at is not null and v_job.state<>'completed' then
    select exists(select 1 from storage.objects o where o.bucket_id in('avatars','visit-media','bug-reports')
                  and (storage.foldername(o.name))[1]=v_job.user_id::text) into v_pending;
    update app_private.account_deletion_jobs set storage_cleanup=case when v_pending then 'pending' else 'completed' end,
      state=case when v_pending then 'processing'::public.deletion_state else 'completed'::public.deletion_state end,
      completed_at=case when v_pending then null else now() end,updated_at=now()
    where id=p_job returning * into v_job;
  end if;
  return app_private.deletion_status_json(v_job);
end$$;
