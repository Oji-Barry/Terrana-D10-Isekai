-- Jimothy's D10 Isekai JRPG: OurSpace pictures can be up to 15 MB (was 3 MB), so animated GIFs fit.
-- Run once in the Supabase SQL Editor. Safe to run more than once.
update storage.buckets set file_size_limit = 15728640 where id = 'ourspace';
