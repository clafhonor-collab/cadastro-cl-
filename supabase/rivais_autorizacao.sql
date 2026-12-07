-- =====================================================================
--  Clãs rivais: só o líder conversa com o banco compartilhado do INFERNUM
--  Rode este arquivo uma vez no Supabase (SQL Editor). Pode rodar de novo.
--  Só ADICIONA uma tabela e uma função e ajusta uma regra: nada é apagado.
--
--  Antes, o site de cada oficial chamava a função "rivals-share" (no
--  Supabase do INFERNUM) com o login dele. Agora:
--  • Os dados dos rivais ficam numa CÓPIA no nosso banco (rival_cache).
--    Oficiais com permissão leem essa cópia; o login deles nunca sai do site.
--  • Só o líder conversa com o banco do INFERNUM: quando abre "Clãs rivais",
--    o site envia os pedidos dos oficiais e atualiza a cópia.
--  • Importar e apagar leituras, para oficiais, SEMPRE vira um pedido para o
--    líder (a não ser que o líder bloqueie a função).
-- =====================================================================

-- ---------- Cópia local dos dados do banco compartilhado ----------
create table if not exists public.rival_cache (
  id         smallint primary key default 1 check (id = 1),
  data       jsonb not null,
  synced_at  timestamptz not null default now(),
  synced_by  uuid references public.profiles(id) on delete set null
);

alter table public.rival_cache enable row level security;

drop policy if exists "rival_cache_select" on public.rival_cache;
create policy "rival_cache_select" on public.rival_cache
  for select to authenticated using (public.officer_can('rivals_view'));

revoke all on public.rival_cache from anon, authenticated;
grant select on public.rival_cache to authenticated;

-- Só o líder grava a cópia (o site dele chama depois de baixar os dados do INFERNUM)
create or replace function public.save_rival_cache(p jsonb) returns timestamptz
language plpgsql security definer set search_path = public as $$
declare v timestamptz := now();
begin
  if public.my_role() is distinct from 'leader' then
    raise exception 'Só o líder atualiza os clãs rivais' using errcode = '42501';
  end if;
  if jsonb_typeof(p -> 'scans') is distinct from 'array' or jsonb_typeof(p -> 'players') is distinct from 'array' then
    raise exception 'Dados dos clãs rivais inválidos';
  end if;
  insert into public.rival_cache (id, data, synced_at, synced_by)
  values (1, jsonb_build_object('scans', p -> 'scans', 'players', p -> 'players', 'log', coalesce(p -> 'log', '[]'::jsonb)), v, auth.uid())
  on conflict (id) do update set data = excluded.data, synced_at = v, synced_by = auth.uid();
  return v;
end $$;

revoke execute on function public.save_rival_cache(jsonb) from public, anon;
grant  execute on function public.save_rival_cache(jsonb) to authenticated;

-- ---------- Pedidos dos oficiais ----------
-- Antes, o oficial só podia pedir aprovação do que o líder marcou como "Precisa de aprovação".
-- Agora, "Importar e apagar leituras" (rivals_import) sempre vira pedido, a não ser que esteja bloqueado.
drop policy if exists "oreq_insert" on public.officer_requests;
create policy "oreq_insert" on public.officer_requests
  for insert to authenticated
  with check (public.my_role() = 'officer' and requested_by = auth.uid() and status = 'pending'
              and decided_by is null
              and (public.officer_perm(perm_key) = 'approval'
                   or (perm_key = 'rivals_import' and public.officer_perm(perm_key) <> 'deny')));

notify pgrst, 'reload schema';
