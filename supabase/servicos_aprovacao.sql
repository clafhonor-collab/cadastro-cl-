-- =====================================================================
--  Services: anúncios passam pela aprovação da staff
--  Rode este arquivo uma vez no Supabase (SQL Editor). Pode rodar de novo.
--  Depende de servicos.sql. Só ADICIONA colunas e troca funções: nada é
--  apagado. Anúncios que já existem continuam aprovados.
--
--  • Anúncio novo: fica "aguardando aprovação" e só aparece para os membros
--    depois que a staff aprovar.
--  • Edição de anúncio já aprovado: os membros continuam vendo o texto
--    aprovado até a staff revisar a edição.
--  • Recusado: quem anunciou vê o motivo, edita e envia de novo.
--  • Quem aprova: o líder e os oficiais com a permissão
--    "Aprovar anúncios de Services". Ninguém aprova o próprio anúncio
--    (só o líder).
--  O "Preciso de piloto" (pilotagem_procura.sql) continua sem aprovação.
-- =====================================================================

alter table public.service_ads add column if not exists status text not null default 'approved'
  check (status in ('pending', 'approved', 'rejected'));
alter table public.service_ads alter column status set default 'pending';
alter table public.service_ads add column if not exists pending     jsonb;        -- edição aguardando revisão
alter table public.service_ads add column if not exists review_note text check (review_note is null or char_length(review_note) <= 300);
alter table public.service_ads add column if not exists edit_note   text check (edit_note is null or char_length(edit_note) <= 300);
alter table public.service_ads add column if not exists reviewed_by uuid references public.profiles(id) on delete set null;
alter table public.service_ads add column if not exists reviewed_at timestamptz;

create or replace function public.service_reviewer() returns boolean
language sql stable security definer set search_path = public as $$
  select public.officer_can('services_review')
$$;

-- ---------- Leitura ----------
create or replace function public.services_board() returns json
language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid(); rv boolean := public.service_reviewer();
begin
  if not public.is_member() then raise exception 'Só membros do clã veem os serviços' using errcode = '42501'; end if;
  return json_build_object(
    'reviewer', rv,
    'ads', coalesce((
      select json_agg(json_build_object(
               'id', a.id, 'author_id', a.author_id, 'author_name', public.service_name(a.author_id),
               'category', a.category, 'title', a.title, 'description', a.description, 'price', a.price, 'contact', a.contact,
               'active', a.active, 'created_at', a.created_at, 'updated_at', a.updated_at, 'status', a.status,
               'mine', a.author_id = me,
               'pending', case when a.author_id = me or rv then a.pending end,
               'review_note', case when a.author_id = me or rv then a.review_note end,
               'edit_note', case when a.author_id = me then a.edit_note end,
               'reviewed_by_name', case when (a.author_id = me or rv) and a.reviewed_by is not null then public.service_name(a.reviewed_by) end,
               'reviewed_at', case when a.author_id = me or rv then a.reviewed_at end,
               'interested', exists (select 1 from public.service_interests i where i.ad_id = a.id and i.user_id = me),
               'interest_count', case when a.author_id = me then (select count(*) from public.service_interests i where i.ad_id = a.id) end)
             order by a.updated_at desc)
        from public.service_ads a join public.profiles p on p.id = a.author_id
       where p.role in ('member', 'officer', 'leader')
         and ((a.status = 'approved' and a.active)                       -- o que todos veem
              or a.author_id = me                                         -- os meus, em qualquer situação
              or (rv and (a.status <> 'approved' or a.pending is not null)))), '[]'::json),  -- staff: o que precisa de revisão
    'interests', coalesce((
      select json_agg(json_build_object('id', i.id, 'ad_id', i.ad_id, 'user_id', i.user_id, 'user_name', public.service_name(i.user_id),
               'message', i.message, 'created_at', i.created_at, 'seen_at', i.seen_at) order by i.created_at desc)
        from public.service_interests i join public.service_ads a on a.id = i.ad_id
       where a.author_id = me), '[]'::json));
end $$;

-- ---------- Publicar ou editar (sempre passa pela staff) ----------
create or replace function public.save_service_ad(p_id bigint, p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  me uuid := auth.uid();
  a public.service_ads;
  v_id bigint;
  v_cat text := p ->> 'category';
  v_title text := btrim(coalesce(p ->> 'title', ''));
  v_desc text := btrim(coalesce(p ->> 'description', ''));
  v_price text := nullif(btrim(coalesce(p ->> 'price', '')), '');
  v_contact text := nullif(btrim(coalesce(p ->> 'contact', '')), '');
  v_active boolean := coalesce((p ->> 'active')::boolean, true);
  v_new jsonb;
begin
  if not public.is_member() then raise exception 'Só membros do clã publicam serviços' using errcode = '42501'; end if;
  if v_cat is null or v_cat not in ('assessoria', 'platina', 'farm_dg', 'farm_bestiario', 'outros') then raise exception 'Escolha a categoria do serviço'; end if;
  if char_length(v_title) < 3 or char_length(v_title) > 80 then raise exception 'O título precisa ter de 3 a 80 caracteres'; end if;
  if char_length(v_desc) < 10 or char_length(v_desc) > 600 then raise exception 'A descrição precisa ter de 10 a 600 caracteres'; end if;
  if char_length(coalesce(v_price, '')) > 60 then raise exception 'O preço pode ter no máximo 60 caracteres'; end if;
  if char_length(coalesce(v_contact, '')) > 100 then raise exception 'O contato pode ter no máximo 100 caracteres'; end if;
  v_new := jsonb_build_object('category', v_cat, 'title', v_title, 'description', v_desc, 'price', v_price, 'contact', v_contact);
  if p_id is null then
    if (select count(*) from public.service_ads where author_id = me) >= 5 then
      raise exception 'Limite de 5 anúncios por pessoa. Exclua um para publicar outro.' using errcode = 'P0001';
    end if;
    insert into public.service_ads (author_id, category, title, description, price, contact, active, status)
    values (me, v_cat, v_title, v_desc, v_price, v_contact, v_active, 'pending') returning id into v_id;
    return v_id;
  end if;
  select * into a from public.service_ads where id = p_id and author_id = me for update;
  if not found then raise exception 'Anúncio não encontrado ou não é seu' using errcode = '42501'; end if;
  if a.status = 'approved' then
    -- Já publicado: o texto aprovado continua no ar; a mudança espera a staff
    if v_new = jsonb_build_object('category', a.category, 'title', a.title, 'description', a.description, 'price', a.price, 'contact', a.contact) then
      update public.service_ads set pending = null, active = v_active where id = a.id;
    else
      update public.service_ads set pending = v_new, edit_note = null, active = v_active where id = a.id;
    end if;
  else
    -- Aguardando ou recusado: troca o texto e volta para a fila da staff
    update public.service_ads
       set category = v_cat, title = v_title, description = v_desc, price = v_price, contact = v_contact,
           active = v_active, status = 'pending', review_note = null, updated_at = now()
     where id = a.id;
  end if;
  return a.id;
end $$;

-- Pausar ou ativar (não passa pela staff)
create or replace function public.set_service_ad_active(p_id bigint, p_active boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  update public.service_ads set active = coalesce(p_active, true) where id = p_id and author_id = auth.uid();
  if not found then raise exception 'Anúncio não encontrado ou não é seu' using errcode = '42501'; end if;
end $$;

-- ---------- Staff aprova ou recusa (anúncio novo ou edição) ----------
create or replace function public.review_service_ad(p_id bigint, p_approve boolean, p_note text) returns void
language plpgsql security definer set search_path = public as $$
declare a public.service_ads; v_note text := nullif(left(btrim(coalesce(p_note, '')), 300), '');
begin
  if not public.service_reviewer() then raise exception 'Você não tem permissão para aprovar anúncios de Services' using errcode = '42501'; end if;
  select * into a from public.service_ads where id = p_id for update;
  if not found then raise exception 'Anúncio não encontrado'; end if;
  if a.author_id = auth.uid() and public.my_role() is distinct from 'leader' then
    raise exception 'Outra pessoa da staff precisa aprovar o seu anúncio' using errcode = '42501';
  end if;
  if a.status = 'pending' then
    update public.service_ads
       set status = case when p_approve then 'approved' else 'rejected' end,
           review_note = case when p_approve then null else v_note end,
           reviewed_by = auth.uid(), reviewed_at = now(), updated_at = case when p_approve then now() else updated_at end
     where id = a.id;
  elsif a.pending is not null then
    if p_approve then
      update public.service_ads
         set category = a.pending ->> 'category', title = a.pending ->> 'title', description = a.pending ->> 'description',
             price = a.pending ->> 'price', contact = a.pending ->> 'contact',
             pending = null, edit_note = null, reviewed_by = auth.uid(), reviewed_at = now(), updated_at = now()
       where id = a.id;
    else
      update public.service_ads set pending = null, edit_note = coalesce(v_note, 'Edição recusada'), reviewed_by = auth.uid(), reviewed_at = now()
       where id = a.id;
    end if;
  else
    raise exception 'Este anúncio não está aguardando revisão';
  end if;
end $$;

-- "Tenho interesse" só em anúncio aprovado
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
  if not found or not a.active or a.status <> 'approved' then raise exception 'Este anúncio não está disponível'; end if;
  if a.author_id = me then raise exception 'Este anúncio é seu'; end if;
  insert into public.service_interests (ad_id, user_id, message)
  values (p_ad, me, nullif(left(btrim(coalesce(p_message, '')), 300), ''))
  on conflict (ad_id, user_id) do update set message = excluded.message, created_at = now(), seen_at = null;
end $$;

revoke execute on function public.service_reviewer(), public.set_service_ad_active(bigint, boolean),
  public.review_service_ad(bigint, boolean, text) from public, anon;
grant execute on function public.set_service_ad_active(bigint, boolean), public.review_service_ad(bigint, boolean, text) to authenticated;

notify pgrst, 'reload schema';
