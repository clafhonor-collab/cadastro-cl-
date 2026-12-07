-- =====================================================================
--  "Preciso de piloto": período em aberto (sem data para terminar)
--  Rode este arquivo uma vez no Supabase (SQL Editor). Pode rodar de novo.
--  Depende de pilotagem_procura.sql. Nada é apagado.
--
--  A data final passa a ser opcional: sem ela, o anúncio vale "a partir de
--  tal dia, por tempo indeterminado" e fica aberto até o dono cancelar ou
--  escolher um piloto.
-- =====================================================================

alter table public.pilot_wanted alter column ends_on drop not null;
-- As regras de data (fim depois do início e no máximo 90 dias) só valem quando há data final

-- ---------- Leitura ----------
create or replace function public.pilot_wanted_board() returns json
language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid(); today date := public.pw_today();
begin
  if not public.is_member() then raise exception 'Só membros do clã' using errcode = '42501'; end if;
  return json_build_object(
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
         and ((w.status = 'open' and (w.ends_on is null or w.ends_on >= today))
              or (w.account_id = me and w.created_at > now() - interval '60 days'))), '[]'::json),
    'offers', coalesce((
      select json_agg(json_build_object(
               'id', o.id, 'wanted_id', o.wanted_id, 'pilot_id', o.pilot_id, 'pilot_name', public.pw_name(o.pilot_id),
               'pilot_only', pp.pilot_only, 'message', o.message, 'status', o.status, 'created_at', o.created_at, 'seen_at', o.seen_at,
               'accounts', (select count(*) from public.account_pilots ap where ap.pilot_id = o.pilot_id and ap.status = 'approved'))
             order by o.created_at)
        from public.pilot_wanted_offers o join public.pilot_wanted w on w.id = o.wanted_id join public.profiles pp on pp.id = o.pilot_id
       where w.account_id = me), '[]'::json),
    'my_offers', coalesce((
      select json_agg(json_build_object('id', o.id, 'wanted_id', o.wanted_id, 'status', o.status, 'decided_at', o.decided_at,
               'account_id', w.account_id, 'account_name', public.pw_name(w.account_id), 'starts_on', w.starts_on, 'ends_on', w.ends_on))
        from public.pilot_wanted_offers o join public.pilot_wanted w on w.id = o.wanted_id
       where o.pilot_id = me and o.created_at > now() - interval '60 days'), '[]'::json));
end $$;

-- ---------- Anunciar ou editar (p_ends nulo = em aberto) ----------
create or replace function public.save_pilot_wanted(p_id bigint, p_starts date, p_ends date, p_note text) returns bigint
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); today date := public.pw_today(); v_id bigint;
begin
  if not public.is_member() then raise exception 'Só membros do clã' using errcode = '42501'; end if;
  if exists (select 1 from public.profiles where id = me and pilot_only) then
    raise exception 'Membro piloto não tem conta própria para ser pilotada';
  end if;
  if p_starts is null then raise exception 'Informe a data de início'; end if;
  if p_starts < today then raise exception 'O período não pode começar no passado'; end if;
  if p_starts > today + 120 then raise exception 'Anuncie com no máximo 120 dias de antecedência'; end if;
  if p_ends is not null then
    if p_ends < p_starts then raise exception 'A data final precisa ser depois da inicial'; end if;
    if p_ends - p_starts > 90 then raise exception 'O período pode ter no máximo 90 dias (ou deixe a data final em aberto)'; end if;
  end if;
  if p_id is null then
    if exists (select 1 from public.pilot_wanted where account_id = me and status = 'open' and (ends_on is null or ends_on >= today)) then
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

-- ---------- Piloto se oferece ----------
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
  if not found or w.status <> 'open' or (w.ends_on is not null and w.ends_on < public.pw_today()) then
    raise exception 'Este anúncio não está mais aberto';
  end if;
  if w.account_id = me then raise exception 'Este anúncio é seu'; end if;
  if exists (select 1 from public.account_pilots where account_id = w.account_id and pilot_id = me and status = 'approved') then
    raise exception 'Você já pilota esta conta';
  end if;
  insert into public.pilot_wanted_offers (wanted_id, pilot_id, message)
  values (p_id, me, nullif(left(btrim(coalesce(p_message, '')), 300), ''))
  on conflict (wanted_id, pilot_id) do update set message = excluded.message, created_at = now(), seen_at = null, status = 'pending', decided_at = null;
end $$;

-- ---------- Dono escolhe o piloto ----------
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
          case when w.ends_on is null then format('Preciso de piloto: a partir de %s, sem data para terminar', to_char(w.starts_on, 'DD/MM'))
               else format('Preciso de piloto: %s a %s', to_char(w.starts_on, 'DD/MM'), to_char(w.ends_on, 'DD/MM')) end,
          now(), w.account_id)
  on conflict (account_id, pilot_id) do update set status = 'approved', decided_at = now(), decided_by = w.account_id;
  update public.pilot_wanted set status = 'filled', chosen_pilot = o.pilot_id, updated_at = now() where id = w.id;
  update public.pilot_wanted_offers set status = case when id = o.id then 'accepted' else 'declined' end, decided_at = now()
   where wanted_id = w.id and status = 'pending';
end $$;

notify pgrst, 'reload schema';
