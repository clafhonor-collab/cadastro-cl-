-- =====================================================================
--  Services: limite de anúncios por membro
--  Rode este arquivo uma vez no Supabase (SQL Editor). Pode rodar de novo.
--  Depende de servicos.sql, servicos_aprovacao.sql, pilotagem.sql e
--  pilotagem_procura.sql. Só ADICIONA verificações: nada é apagado.
--
--  • Até 5 anúncios por membro, SOMANDO todos os tipos: anúncios de
--    serviço, anúncio de piloto (Pilotagem) e "Preciso de piloto" aberto.
--  • 1 anúncio por tipo: um por categoria de serviço (Assessoria de conta,
--    Venda de platina, Farm de DG, Farm Bestiário, Outros), um anúncio de
--    piloto e um "Preciso de piloto" aberto por vez.
--  Anúncios que já existem continuam no ar; o limite vale para os novos.
-- =====================================================================

-- Quantos anúncios a pessoa tem em Services (todos os tipos)
create or replace function public.member_ads_total(p uuid) returns int
language sql stable security definer set search_path = public as $$
  select (select count(*) from public.service_ads where author_id = p)::int
       + (select count(*) from public.pilot_offers where pilot_id = p)::int
       + (select count(*) from public.pilot_wanted
           where account_id = p and status = 'open' and (ends_on is null or ends_on >= public.pw_today()))::int
$$;

create or replace function public.ads_limit_guard() returns trigger
language plpgsql security definer set search_path = public as $$
declare who uuid;
begin
  if tg_table_name = 'service_ads' then who := new.author_id;
  elsif tg_table_name = 'pilot_offers' then
    who := new.pilot_id;
    -- Editar o anúncio de piloto que já existe não é anúncio novo
    if exists (select 1 from public.pilot_offers where pilot_id = new.pilot_id) then return new; end if;
  else who := new.account_id;
  end if;
  if public.member_ads_total(who) >= 5 then
    raise exception 'Limite de 5 anúncios em Services por membro (somando serviços, anúncio de piloto e "Preciso de piloto"). Exclua um para publicar outro.'
      using errcode = 'P0001';
  end if;
  return new;
end $$;

drop trigger if exists ads_limit on public.service_ads;
create trigger ads_limit before insert on public.service_ads for each row execute function public.ads_limit_guard();
drop trigger if exists ads_limit on public.pilot_offers;
create trigger ads_limit before insert on public.pilot_offers for each row execute function public.ads_limit_guard();
drop trigger if exists ads_limit on public.pilot_wanted;
create trigger ads_limit before insert on public.pilot_wanted for each row execute function public.ads_limit_guard();

-- 1 anúncio de serviço por categoria (vale também para a edição em revisão)
create or replace function public.service_ads_one_per_category() returns trigger
language plpgsql security definer set search_path = public as $$
declare cats text[] := array_remove(array[new.category, new.pending ->> 'category'], null);
begin
  if exists (select 1 from public.service_ads a
              where a.author_id = new.author_id and a.id is distinct from new.id
                and (a.category = any(cats) or (a.pending ->> 'category') = any(cats))) then
    raise exception 'Você já tem um anúncio nesta categoria. Edite o anúncio que já existe (1 anúncio por tipo).'
      using errcode = 'P0001';
  end if;
  return new;
end $$;

drop trigger if exists service_ads_one_per_category on public.service_ads;
create trigger service_ads_one_per_category before insert or update of category, pending on public.service_ads
  for each row execute function public.service_ads_one_per_category();

revoke execute on function public.member_ads_total(uuid), public.ads_limit_guard(), public.service_ads_one_per_category() from public, anon, authenticated;

notify pgrst, 'reload schema';
