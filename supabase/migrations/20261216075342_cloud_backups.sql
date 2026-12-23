-- Cloud copies of the app's encrypted backups (.denc files).
--
-- Every file is encrypted on the device with the owner's backup password
-- before upload, so the bucket only ever holds ciphertext. Access is limited
-- to signed-in users; with sign-ups disabled (supabase/config.jsonc), that is
-- only the single account created by hand in the dashboard.
--
-- Written to be safe to run on a project where the bucket or policies were
-- already created by hand from the dashboard.

insert into storage.buckets (id, name, public, file_size_limit)
values ('backups', 'backups', false, 52428800) -- 50 MiB
on conflict (id) do update
  set public = false;

drop policy if exists "backups read" on storage.objects;
drop policy if exists "backups upload" on storage.objects;
drop policy if exists "backups update" on storage.objects;
drop policy if exists "backups delete" on storage.objects;

-- List and download.
create policy "backups read" on storage.objects
  for select to authenticated
  using (bucket_id = 'backups');

-- Upload.
create policy "backups upload" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'backups');

-- Overwrite (the app uploads with x-upsert so a retried upload succeeds).
create policy "backups update" on storage.objects
  for update to authenticated
  using (bucket_id = 'backups')
  with check (bucket_id = 'backups');

-- Pruning: the app keeps the newest 30 and deletes the rest.
create policy "backups delete" on storage.objects
  for delete to authenticated
  using (bucket_id = 'backups');
