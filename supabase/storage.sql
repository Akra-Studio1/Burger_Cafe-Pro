-- Хранилище фото блюд: читают все, загружают только сотрудники с правом «меню».
-- Только изображения jpg/png/webp до 2 МБ.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('menu', 'menu', true, 2097152, array['image/jpeg','image/png','image/webp'])
on conflict (id) do update set file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists menu_upload on storage.objects;
create policy menu_upload on storage.objects for insert to authenticated
  with check (bucket_id = 'menu' and public.has_perm((select id from public.cafes where slug = 'burger-cafe'), 'menu'));
drop policy if exists menu_update on storage.objects;
create policy menu_update on storage.objects for update to authenticated
  using (bucket_id = 'menu' and public.has_perm((select id from public.cafes where slug = 'burger-cafe'), 'menu'));
drop policy if exists menu_delete on storage.objects;
create policy menu_delete on storage.objects for delete to authenticated
  using (bucket_id = 'menu' and public.has_perm((select id from public.cafes where slug = 'burger-cafe'), 'menu'));
