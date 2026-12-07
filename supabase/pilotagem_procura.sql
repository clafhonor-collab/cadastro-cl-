-- =====================================================================
--  Pilotagem: "Preciso de piloto" (o membro anuncia o período)
--  Rode este arquivo uma vez no Supabase (SQL Editor). Pode rodar de novo.
--  Só CRIA tabelas e funções novas: nenhum dado existente é alterado.
--
--  Fluxo:
--  1) Qualquer membro com conta própria (não precisa ser piloto) anuncia
--     que precisa de piloto de uma data a outra (até 90 dias), com um
--     recado opcional. Um anúncio aberto por conta.
--  2) Os pilotos do clã (membros piloto e quem marcou "Também sou piloto")
--     veem o anúncio e se oferecem ("Posso pilotar").
--  3) O dono da conta escolhe um piloto: ele passa a pilotar a conta
--     (o mesmo vínculo da Pilotagem, em account_pilots) e o anúncio fecha.
--  Líder e oficiais podem remover anúncios. Os membros só recebem nomes.
-- =====================================================================

create table if not exists public.pilot_wanted (
  id            bigint generated always as identity primary key,
  account_id    uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  starts_on     date not null,
  ends_on       date not null,
  note          text check (note is null or char_length(note) <= 300),
  status        text not null default 'open' check (status in ('open', 'filled', 'cancelled')),
  chosen_pilot  uuid references public.profiles(id) on delete set null,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  check (ends_on >= starts_on),
  check (ends_on - starts_on <= 90)
);
create index if not exists pilot_wanted_account_idx on public.pilot_wanted (account_id, status);

create table if not exists public.pilot_wanted_offers (
  id          bigint generated always as identity primary key,
  wanted_id   bigint not null references public.pilot_wanted(id) on delete cascade,
  pilot_id    uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  message     text check (message is null or char_length(message) <= 300),
  status      text not null default 'pending' check (status in ('pending', 'accepted', 'declined')),
  created_at  timestamptz not null default now(),
  decided_at  timestamptz,
  seen_at     timestamptz,
  unique (wanted_id, pilot_id)
);

-- Tudo passa pelas funções abaixo
alter table public.pilot_wanted enable row level security;
alter table public.pilot_wanted_offers enable row level security;
revoke all on public.pilot_wanted, public.pilot_wanted_offers from anon, authenticated;

create or replace function public.pw_today() returns date
language sql stable as $$ select (now() at time zone 'America/Sao_Paulo')::date $$;

create or replace function public.pw_name(p uuid) returns text
language sql stable security definer set search_path = public as $$
  select coalesce(nullif(btrim(game_name), ''), nullif(btrim(google_name), ''), 'Membro') from public.profiles where id = p
$$;

-- ---------- Leitura ----------
create or replace function public.pilot_wanted_board() returns json
language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid(); today date := public.pw_today();
begin
  if not public.is_member() then raise exception 'Só membros do clã' using errcode = '42501'; end if;
  return json_build_object(
    -- anúncios abertos (de todos) + os meus dos últimos 60 dias
    'wanted', coalesce((
      select json_agg(json_build_object(
               'id', w.id, 'account_id', w.account_id, 'account_name', public.pw_name(w.account_id), 'account_class', p.char_class,
               'starts_on', w.starts_on, 'ends_on', w.ends_on, 'note', w.note, 'status', w.status, 'created_at', w.created_at,
               'mine', w.account_id = me,
               'chosen_pilot', case when w.account_id = me then w.chosen_pilot end,
               'chosen_pilot_name', case when w.account_id = me and w.chosen_pilot is not null then public.pw_name(w.chosen_pilot) end,
               'my_offer', (select o.status from public.pilot_wanted_offers o where o.wanted_id = w.id and o.pilot_id = me),
               'offer_count', case when w.account_id = me then (select count(*) from public.pilot_wanted_offers o where o.wanted_id = w.id) end)
             order by w.starts_on, w.id)
        from public.pilot_wanted w join public.profiles p on p.id = w.account_id
       where p.role in ('member', 'officer', 'leader')
         and ((w.status = 'open' and w.ends_on >= today)
              or (w.account_id = me and w.created_at > now() - interval '60 days'))), '[]'::json),
    -- quem se ofereceu nos meus anúncios
    'offers', coalesce((
      select json_agg(json_build_object(
               'id', o.id, 'wanted_id', o.wanted_id, 'pilot_id', o.pilot_id, 'pilot_name', public.pw_name(o.pilot_id),
               'pilot_only', pp.pilot_only, 'message', o.message, 'status', o.status, 'created_at', o.created_at, 'seen_at', o.seen_at,
               'accounts', (select count(*) from public.account_pilots ap where ap.pilot_id = o.pilot_id and ap.status = 'approved'))
             order by o.created_at)
        from public.pilot_wanted_offers o join public.pilot_wanted w on w.id = o.wanted_id join public.profiles pp on pp.id = o.pilot_id
       where w.account_id = me), '[]'::json),
    -- as minhas ofertas (para o aviso de "você foi escolhido")
    'my_offers', coalesce((
      select json_agg(json_build_object('id', o.id, 'wanted_id', o.wanted_id, 'status', o.status, 'decided_at', o.decided_at,
               'account_id', w.account_id, 'account_name', public.pw_name(w.account_id), 'starts_on', w.starts_on, 'ends_on', w.ends_on))
        from public.pilot_wanted_offers o join public.pilot_wanted w on w.id = o.wanted_id
       where o.pilot_id = me and o.created_at > now() - interval '60 days'), '[]'::json));
end $$;

-- ---------- Anunciar (ou editar) que preciso de piloto ----------
create or replace function public.save_pilot_wanted(p_id bigint, p_starts date, p_ends date, p_note text) returns bigint
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); today date := public.pw_today(); v_id bigint;
begin
  if not public.is_member() then raise exception 'Só membros do clã' using errcode = '42501'; end if;
  if exists (select 1 from public.profiles where id = me and pilot_only) then
    raise exception 'Membro piloto não tem conta própria para ser pilotada';
  end if;
  if p_starts is null or p_ends is null then raise exception 'Informe o período'; end if;
  if p_starts < today then raise exception 'O período não pode começar no passado'; end if;
  if p_ends < p_starts then raise exception 'A data final precisa ser depois da inicial'; end if;
  if p_ends - p_starts > 90 then raise exception 'O período pode ter no máximo 90 dias'; end if;
  if p_starts > today + 120 then raise exception 'Anuncie com no máximo 120 dias de antecedência'; end if;
  if p_id is null then
    if exists (select 1 from public.pilot_wanted where account_id = me and status = 'open' and ends_on >= today) then
      raise exception 'Você já tem um anúncio aberto. Edite ou cancele o atual.';
    end if;
    insert into public.pilot_wanted (account_id, starts_on, ends_on, note)
    values (me, p_starts, p_ends, nullif(left(btrim(coalesce(p_note, '')), 300), '')) returning id into v_id;
  else
    update public.pilot_wanted set starts_on = p_starts, ends_on = p_ends,
           note = nullif(left(btrim(coalesce(p_note, '')), 300), ''), updated_at = now()
     where id = p_id and account_id = me and status = 'open'
    returning id into v_id;
    if v_id is null then raise exception 'Anúncio não encontrado ou já fechado'; end if;
  end if;
  return v_id;
end $$;

-- ---------- Cancelar (dono) ou remover (liderança) ----------
create or replace function public.cancel_pilot_wanted(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare w public.pilot_wanted;
begin
  select * into w from public.pilot_wanted where id = p_id;
  if not found then return; end if;
  if w.account_id is distinct from auth.uid() and not public.is_officer() then
    raise exception 'Só o dono da conta ou a liderança' using errcode = '42501';
  end if;
  if w.status <> 'open' then return; end if;
  update public.pilot_wanted set status = 'cancelled', updated_at = now() where id = p_id;
  update public.pilot_wanted_offers set status = 'declined', decided_at = now() where wanted_id = p_id and status = 'pending';
end $$;

-- ---------- Piloto se oferece (p_on = false desfaz) ----------
create or replace function public.offer_pilot_wanted(p_id bigint, p_message text, p_on boolean) returns void
language plpgsql security definer set search_path = public as $$
declare w public.pilot_wanted; me uuid := auth.uid();
begin
  if not public.is_member() then raise exception 'Só membros do clã' using errcode = '42501'; end if;
  if not coalesce(p_on, true) then
    delete from public.pilot_wanted_offers where wanted_id = p_id and pilot_id = me and status = 'pending';
    return;
  end if;
  if not exists (select 1 from public.profiles where id = me and (is_pilot or pilot_only)) then
    raise exception 'Só pilotos podem se oferecer. Marque "Também sou piloto" em Editar perfil.';
  end if;
  select * into w from public.pilot_wanted where id = p_id;
  if not found or w.status <> 'open' or w.ends_on < public.pw_today() then raise exception 'Este anúncio não está mais aberto'; end if;
  if w.account_id = me then raise exception 'Este anúncio é seu'; end if;
  if exists (select 1 from public.account_pilots where account_id = w.account_id and pilot_id = me and status = 'approved') then
    raise exception 'Você já pilota esta conta';
  end if;
  insert into public.pilot_wanted_offers (wanted_id, pilot_id, message)
  values (p_id, me, nullif(left(btrim(coalesce(p_message, '')), 300), ''))
  on conflict (wanted_id, pilot_id) do update set message = excluded.message, created_at = now(), seen_at = null, status = 'pending', decided_at = null;
end $$;

-- ---------- Dono escolhe o piloto: ele passa a pilotar a conta ----------
create or replace function public.accept_pilot_wanted_offer(p_offer bigint) returns void
language plpgsql security definer set search_path = public as $$
declare o public.pilot_wanted_offers; w public.pilot_wanted;
begin
  select * into o from public.pilot_wanted_offers where id = p_offer for update;
  if not found then raise exception 'Oferta não encontrada'; end if;
  select * into w from public.pilot_wanted where id = o.wanted_id for update;
  if w.account_id is distinct from auth.uid() then raise exception 'Só o dono da conta escolhe o piloto' using errcode = '42501'; end if;
  if w.status <> 'open' then raise exception 'Este anúncio já foi fechado'; end if;
  if o.status <> 'pending' then raise exception 'Esta oferta não está mais disponível'; end if;
  if not public.is_active_account(o.pilot_id) then raise exception 'Este piloto não está mais no clã'; end if;
  insert into public.account_pilots (account_id, pilot_id, status, reason, decided_at, decided_by)
  values (w.account_id, o.pilot_id, 'approved',
          format('Preciso de piloto: %s a %s', to_char(w.starts_on, 'DD/MM'), to_char(w.ends_on, 'DD/MM')), now(), w.account_id)
  on conflict (account_id, pilot_id) do update set status = 'approved', decided_at = now(), decided_by = w.account_id;
  update public.pilot_wanted set status = 'filled', chosen_pilot = o.pilot_id, updated_at = now() where id = w.id;
  update public.pilot_wanted_offers set status = case when id = o.id then 'accepted' else 'declined' end, decided_at = now()
   where wanted_id = w.id and status = 'pending';
end $$;

-- Dono viu as ofertas: o aviso some do sininho
create or replace function public.mark_pilot_wanted_seen() returns void
language sql security definer set search_path = public as $$
  update public.pilot_wanted_offers o set seen_at = now()
    from public.pilot_wanted w
   where w.id = o.wanted_id and w.account_id = auth.uid() and o.seen_at is null
$$;

revoke execute on function public.pw_today(), public.pw_name(uuid), public.pilot_wanted_board(),
  public.save_pilot_wanted(bigint, date, date, text), public.cancel_pilot_wanted(bigint),
  public.offer_pilot_wanted(bigint, text, boolean), public.accept_pilot_wanted_offer(bigint), public.mark_pilot_wanted_seen() from public, anon;
grant execute on function public.pilot_wanted_board(), public.save_pilot_wanted(bigint, date, date, text), public.cancel_pilot_wanted(bigint),
  public.offer_pilot_wanted(bigint, text, boolean), public.accept_pilot_wanted_offer(bigint), public.mark_pilot_wanted_seen() to authenticated;

notify pgrst, 'reload schema';
