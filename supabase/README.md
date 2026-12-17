# Shared Supabase database

The public Ecofarms website and Farmers Connect application consume the shared DVL Projects Supabase database.

**Database migration ownership is centralized in the [Ecofarms Management Hub repository](https://github.com/Heezmos/Ecofarms-Management-Hub/tree/main/supabase/migrations).** That directory is synchronized to the live remote migration ledger and is the only active source for Ecofarms and Farmers Connect schema migrations.

Legacy migration files formerly stored in this repository have been moved to `supabase/archive/legacy/` for traceability only. They include superseded filenames and unapplied drafts; they must not be run with the Supabase CLI or copied back into an active migrations directory.
