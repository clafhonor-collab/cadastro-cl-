-- =====================================================================
--  Services: anúncios de serviços dos membros (Assessoria de conta, Venda
--  de platina, Farm de DG, Farm Bestiário e outros). A Pilotagem continua
--  no módulo próprio (pilotagem.sql), agora dentro da aba Services.
--  Rode este arquivo uma vez no Supabase (SQL Editor). Pode rodar de novo.
--  Só CRIA tabelas e funções novas: nenhum dado existente é alterado.
--
--  Regras:
--  • Membros ativos veem os anúncios ativos e publicam os próprios (até 5).
--  • O anúncio aparece na hora. Quem publicou edita, pausa ou exclui;
--    líder e oficiais podem remover qualquer anúncio.
--  • "Tenho interesse": avisa quem anunciou (no sininho), com uma mensagem
--    opcional. Só quem anunciou vê quem demonstrou interesse.
--  • Os membros só recebem o NOME de quem anunciou (sem foto, telefone ou
--    perfil), seguindo as regras de privacidade do site.
-- =====================================================================

create table if not exists public.service_ads (
  id          bigint generated always as identity primary key,
  author_id   uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  category    text not null check (category in ('assessoria', 'platina', 'farm_dg', 'farm_bestiario', 'outros')),
  title       text not null check (char_length(btrim(title)) between 3 and 80),
  description text not null check (char_length(btrim(description)) between 10 and 600),
  price       text check (price is null or char_length(price) <= 60),
  contact     text check (contact is null or char_length(contact) <= 100),
  active      boolean not null default true,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create index if not exists service_ads_author_idx on public.service_ads (author_id);

create table if not exists public.service_interests (
  id          bigint generated always as identity primary key,
  ad_id       bigint not null references public.service_ads(id) on delete cascade,
  user_id     uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  message     text check (message is null or char_length(message) <= 300),
  created_at  timestamptz not null default now(),
  seen_at     timestamptz,
  unique (ad_id, user_id)
);

-- Tudo passa pelas funções abaixo (nada de leitura ou escrita direta nas tabelas)
alter table public.service_ads enable row level security;
alter table public.service_interests enable row level security;
revoke all on public.service_ads, public.service_interests from anon, authenticated;

-- Nome que aparece para os membros
create or replace function public.service_name(p uuid) returns text
language sql stable security definer set search_path = public as $$
  select coalesce(nullif(btrim(game_name), ''), nullif(btrim(google_name), ''), 'Membro') from public.profiles where id = p
$$;

-- ---------- Leitura: anúncios + interesses que me dizem respeito ----------
create or replace function public.services_board() returns json
language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if not public.is_member() then raise exception 'Só membros do clã veem os serviços' using errcode = '42501'; end if;
  return json_build_object(
    'ads', coalesce((
      select json_agg(json_build_object(
               'id', a.id, 'author_id', a.author_id, 'author_name', public.service_name(a.author_id),
               'category', a.category, 'title', a.title, 'description', a.description, 'price', a.price, 'contact', a.contact,
               'active', a.active, 'created_at', a.created_at, 'updated_at', a.updated_at,
               'mine', a.author_id = me,
               'interested', exists (select 1 from public.service_interests i where i.ad_id = a.id and i.user_id = me),
               'interest_count', case when a.author_id = me then (select count(*) from public.service_interests i where i.ad_id = a.id) end)
             order by a.updated_at desc)
        from public.service_ads a join public.profiles p on p.id = a.author_id
       where p.role in ('member', 'officer', 'leader') and (a.active or a.author_id = me)), '[]'::json),
    'interests', coalesce((
      select json_agg(json_build_object('id', i.id, 'ad_id', i.ad_id, 'user_id', i.user_id, 'user_name', public.service_name(i.user_id),
               'message', i.message, 'created_at', i.created_at, 'seen_at', i.seen_at) order by i.created_at desc)
        from public.service_interests i join public.service_ads a on a.id = i.ad_id
       where a.author_id = me), '[]'::json));
end $$;

-- ---------- Publicar ou editar o próprio anúncio ----------
create or replace function public.save_service_ad(p_id bigint, p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  me uuid := auth.uid();
  v_id bigint;
  v_cat text := p ->> 'category';
  v_title text := btrim(coalesce(p ->> 'title', ''));
  v_desc text := btrim(coalesce(p ->> 'description', ''));
  v_price text := nullif(btrim(coalesce(p ->> 'price', '')), '');
  v_contact text := nullif(btrim(coalesce(p ->> 'contact', '')), '');
  v_active boolean := coalesce((p ->> 'active')::boolean, true);
begin
  if not public.is_member() then raise exception 'Só membros do clã publicam serviços' using errcode = '42501'; end if;
  if v_cat is null or v_cat not in ('assessoria', 'platina', 'farm_dg', 'farm_bestiario', 'outros') then raise exception 'Escolha a categoria do serviço'; end if;
  if char_length(v_title) < 3 or char_length(v_title) > 80 then raise exception 'O título precisa ter de 3 a 80 caracteres'; end if;
  if char_length(v_desc) < 10 or char_length(v_desc) > 600 then raise exception 'A descrição precisa ter de 10 a 600 caracteres'; end if;
  if char_length(coalesce(v_price, '')) > 60 then raise exception 'O preço pode ter no máximo 60 caracteres'; end if;
  if char_length(coalesce(v_contact, '')) > 100 then raise exception 'O contato pode ter no máximo 100 caracteres'; end if;
  if p_id is null then
    if (select count(*) from public.service_ads where author_id = me) >= 5 then
      raise exception 'Limite de 5 anúncios por pessoa. Exclua um para publicar outro.' using errcode = 'P0001';
    end if;
    insert into public.service_ads (author_id, category, title, description, price, contact, active)
    values (me, v_cat, v_title, v_desc, v_price, v_contact, v_active) returning id into v_id;
  else
    update public.service_ads
       set category = v_cat, title = v_title, description = v_desc, price = v_price, contact = v_contact,
           active = v_active, updated_at = now()
     where id = p_id and author_id = me
    returning id into v_id;
    if v_id is null then raise exception 'Anúncio não encontrado ou não é seu' using errcode = '42501'; end if;
  end if;
  return v_id;
end $$;

-- ---------- Excluir: o autor, ou a liderança (moderação) ----------
create or replace function public.delete_service_ad(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare a public.service_ads;
begin
  select * into a from public.service_ads where id = p_id;
  if not found then return; end if;
  if a.author_id is distinct from auth.uid() and not public.is_officer() then
    raise exception 'Só quem publicou ou a liderança podem excluir este anúncio' using errcode = '42501';
  end if;
  delete from public.service_ads where id = p_id;
end $$;

-- ---------- "Tenho interesse" (p_on = false desfaz) ----------
create or replace function public.service_interest(p_ad bigint, p_message text, p_on boolean) returns void
language plpgsql security definer set search_path = public as $$
declare a public.service_ads; me uuid := auth.uid();
begin
  if not public.is_member() then raise exception 'Só membros do clã' using errcode = '42501'; end if;
  if not coalesce(p_on, true) then
    delete from public.service_interests where ad_id = p_ad and user_id = me;
    return;
  end if;
  select * into a from public.service_ads where id = p_ad;
  if not found or not a.active then raise exception 'Este anúncio não está disponível'; end if;
  if a.author_id = me then raise exception 'Este anúncio é seu'; end if;
  insert into public.service_interests (ad_id, user_id, message)
  values (p_ad, me, nullif(left(btrim(coalesce(p_message, '')), 300), ''))
  on conflict (ad_id, user_id) do update set message = excluded.message, created_at = now(), seen_at = null;
end $$;

-- Quem anunciou abriu a aba: marca os interesses como vistos (o aviso some do sininho)
create or replace function public.mark_service_interests_seen() returns void
language sql security definer set search_path = public as $$
  update public.service_interests i set seen_at = now()
    from public.service_ads a
   where a.id = i.ad_id and a.author_id = auth.uid() and i.seen_at is null
$$;

revoke execute on function public.service_name(uuid), public.services_board(), public.save_service_ad(bigint, jsonb),
  public.delete_service_ad(bigint), public.service_interest(bigint, text, boolean), public.mark_service_interests_seen() from public, anon;
grant execute on function public.services_board(), public.save_service_ad(bigint, jsonb),
  public.delete_service_ad(bigint), public.service_interest(bigint, text, boolean), public.mark_service_interests_seen() to authenticated;

notify pgrst, 'reload schema';
