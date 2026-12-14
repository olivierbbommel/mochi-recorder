-- In-person recordings: the iPhone hands its audio to the Mac that tells the voices apart.
-- A private bucket, reached only through mochi-api (service role); each file is deleted as soon as
-- the Mac has it, and anything left over after 7 days is deleted too.
insert into storage.buckets (id, name, public, file_size_limit)
values ('handoff', 'handoff', false, 52428800)
on conflict (id) do nothing;
