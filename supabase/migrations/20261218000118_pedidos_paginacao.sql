-- -----------------------------------------------------------------------------
-- 00118 — PAGINAÇÃO DO pedidos_listar
--
-- O PostgREST trunca o resultado de qualquer RPC em `max_rows` (1000). Para uma
-- fábrica com mais de 1000 peças (ex.: Romanzza, 1480), a tela de conferência
-- só via as 1000 primeiras — e a busca por etiqueta não achava as demais.
-- Aqui o RPC ganha p_limite/p_offset para o app buscar em páginas e carregar
-- tudo.
--
-- Mantém o mesmo contrato de segurança: a empresa sempre vem da sessão.
-- -----------------------------------------------------------------------------

drop function if exists public.pedidos_listar(text, integer);

create or replace function public.pedidos_listar(
    p_token    text,
    p_idlayout integer,
    p_limite   integer default null,
    p_offset   integer default 0
)
returns setof public.pedido
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
    v_sessao public.sessao := public.sessao_aberta(p_token);
begin
    return query
        select p.*
        from public.pedido p
        where p.empresa_id = v_sessao.empresa_id
          and p.idlayout = p_idlayout
        order by p.id
        limit greatest(coalesce(p_limite, 1000), 1)
        offset greatest(p_offset, 0);
end;
$$;

/* mesmo fechamento dos demais RPCs autenticados: só anon/authenticated */
revoke all on function public.pedidos_listar(text, integer, integer, integer) from public;
grant execute on function public.pedidos_listar(text, integer, integer, integer) to anon, authenticated;
