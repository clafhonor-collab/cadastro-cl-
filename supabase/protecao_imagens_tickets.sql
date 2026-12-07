-- =====================================================================
--  Proteção extra das imagens dos tickets
--  Rode este arquivo uma vez no Supabase (SQL Editor). Pode rodar de novo.
--  Só ADICIONA uma verificação: nenhuma imagem ou mensagem é apagada.
--
--  As imagens ficam num espaço PRIVADO (bucket "tickets"): só o autor do
--  ticket e a staff da categoria veem, por links que expiram em 1 hora.
--  Esta verificação fecha uma brecha: antes, quem soubesse o caminho de uma
--  imagem de outro ticket podia anexá-la à própria mensagem e ganhar acesso
--  a ela. Agora cada mensagem só aceita imagens que a própria pessoa enviou
--  e que ainda não estão em outra mensagem.
-- =====================================================================

create or replace function public.ticket_images_guard() returns trigger
language plpgsql security definer set search_path = public, storage as $$
declare img text;
begin
  if coalesce(cardinality(new.images), 0) = 0 then return new; end if;
  foreach img in array new.images loop
    if not exists (select 1 from storage.objects o
                    where o.bucket_id = 'tickets' and o.name = img and o.owner = new.author_id) then
      raise exception 'Imagem inválida: envie a imagem pelo site' using errcode = '42501';
    end if;
    if exists (select 1 from public.ticket_messages m
                where img = any(m.images) and m.id is distinct from new.id) then
      raise exception 'Esta imagem já está em outra mensagem' using errcode = '42501';
    end if;
  end loop;
  return new;
end $$;

revoke execute on function public.ticket_images_guard() from public, anon, authenticated;

drop trigger if exists ticket_images_guard on public.ticket_messages;
create trigger ticket_images_guard before insert or update of images on public.ticket_messages
  for each row execute function public.ticket_images_guard();
