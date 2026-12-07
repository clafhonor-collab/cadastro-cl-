-- =====================================================================
--  Segurança: nomes sem < e > e login por e-mail sem mostrar o nome
--  Rode este arquivo uma vez no Supabase (SQL Editor). Pode rodar de novo.
--
--  1) Nick (game_name) e nome da conta (google_name) não aceitam mais os
--     caracteres < e > (usados para injetar código em páginas). Eles são
--     tirados automaticamente em todo cadastro e alteração, inclusive no
--     nome que vem do Google ou do cadastro por e-mail.
--     Os nomes que já existem com < ou > são limpos agora (o resto do nome
--     fica igual).
--  2) A tela de login por e-mail não mostra mais o nome mascarado do dono
--     do e-mail ("Va*****a"): só diz se existe uma conta.
-- =====================================================================

-- ---------- 1) Nomes sem < e > ----------
create or replace function public.profile_clean_names() returns trigger
language plpgsql set search_path = public as $$
begin
  if new.game_name is not null and new.game_name ~ '[<>]' then
    new.game_name := nullif(btrim(translate(new.game_name, '<>', '')), '');
  end if;
  if new.google_name is not null and new.google_name ~ '[<>]' then
    new.google_name := coalesce(nullif(btrim(translate(new.google_name, '<>', '')), ''), 'Sem nome');
  end if;
  -- nome vindo do Google/cadastro: no máximo 80 caracteres
  if char_length(new.google_name) > 80 then new.google_name := left(new.google_name, 80); end if;
  return new;
end $$;

-- O nome começa com "a_" para rodar antes dos outros gatilhos (ex.: o do nick repetido)
drop trigger if exists a_profile_clean_names on public.profiles;
create trigger a_profile_clean_names before insert or update of game_name, google_name on public.profiles
  for each row execute function public.profile_clean_names();

-- Limpa os nomes que já existem
update public.profiles
   set game_name = game_name, google_name = google_name
 where game_name ~ '[<>]' or google_name ~ '[<>]' or char_length(google_name) > 80;

-- ---------- 2) Login por e-mail: só diz se a conta existe ----------
create or replace function public.login_lookup(p_email text) returns text
language sql stable security definer set search_path = public as $$
  select case when exists (
    select 1
      from auth.users u
      join public.profiles p on p.id = u.id
     where lower(u.email) = lower(trim(p_email))
       and length(trim(coalesce(p_email, ''))) between 3 and 254
  ) then 'ok' end;
$$;

revoke execute on function public.login_lookup(text) from public;
grant  execute on function public.login_lookup(text) to anon, authenticated;

notify pgrst, 'reload schema';
