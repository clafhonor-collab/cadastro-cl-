-- =====================================================================
--  Codinomes dos membros (só líder e oficiais)
--  Rode este arquivo uma vez no Supabase (SQL Editor).
--  Só CRIA uma tabela nova: nenhum dado existente é alterado ou apagado.
--
--  A liderança dá um codinome para qualquer membro (ex.: o apelido que o clã
--  usa no Discord/WhatsApp). O codinome aparece ao lado do nome e funciona na
--  busca das listas do site. Membros comuns não conseguem ler esta tabela.
-- =====================================================================

create table if not exists public.member_codenames (
  user_id    uuid primary key references public.profiles(id) on delete cascade,
  codename   text not null check (char_length(btrim(codename)) between 1 and 40),
  updated_by uuid references public.profiles(id) on delete set null,
  updated_at timestamptz not null default now()
);

-- Um codinome não se repete (sem diferenciar maiúsculas/minúsculas)
create unique index if not exists member_codenames_unique on public.member_codenames (lower(btrim(codename)));

alter table public.member_codenames enable row level security;

drop policy if exists "codenames_select" on public.member_codenames;
create policy "codenames_select" on public.member_codenames
  for select to authenticated using (public.is_officer());

drop policy if exists "codenames_insert" on public.member_codenames;
create policy "codenames_insert" on public.member_codenames
  for insert to authenticated with check (public.is_officer() and updated_by = auth.uid());

drop policy if exists "codenames_update" on public.member_codenames;
create policy "codenames_update" on public.member_codenames
  for update to authenticated using (public.is_officer()) with check (public.is_officer() and updated_by = auth.uid());

drop policy if exists "codenames_delete" on public.member_codenames;
create policy "codenames_delete" on public.member_codenames
  for delete to authenticated using (public.is_officer());

revoke all on public.member_codenames from anon;
grant select, insert, update, delete on public.member_codenames to authenticated;

-- Faz a API do Supabase enxergar a tabela nova na hora
notify pgrst, 'reload schema';
